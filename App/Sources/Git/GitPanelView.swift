import SwiftUI
import GitPanelCore
import WorktreeCore
import ThemeCoreSwiftUI

/// Which of the git panel's two content modes is showing below the header.
enum GitPanelMode: String, CaseIterable {
  case changes = "Changes"
  case history = "History"
}

/// Composes the git panel: a "Showing:" picker when agents have their own copies, branch header
/// (branch switcher, Refresh, and a ⋯ menu for fetch, pull, and stash), the commit/push bar, a
/// Changes/History tab switch, and the changed-files list over the selected file's diff (or commit
/// history). It lives in the window's narrow sidebar (at least 260 pt, `ContentView`), so sections
/// stack vertically rather than side-by-side.
struct GitPanelView: View {
  let viewModel: GitPanelViewModel
  /// Your folder, then this project's agent copies (`GitPanelLocations`).
  let locations: [GitPanelLocation]
  let shown: GitPanelLocation
  let onShow: (GitPanelLocation) -> Void
  /// Owned above this view, which is rebuilt on every folder switch.
  @Binding var mode: GitPanelMode

  @State private var isShowingStashes = false

  /// Three lines of the commit box's font (16 pt each at `row` monospaced) and 2 pt: measured in an
  /// off-screen `TextEditor`, which draws with no inset.
  private static let commitBoxHeight: CGFloat = 50

  var body: some View {
    VStack(spacing: 0) {
      header
      // Message, Commit and Push sit at the top, under the branch: nothing the panel needs sits at
      // the window's bottom edge, which can be dragged off screen. A failed command reports here too.
      commitBar
      if let errorMessage = viewModel.errorMessage {
        errorBanner(errorMessage)
          .overlay(alignment: .topTrailing) {
            Button("Dismiss", systemImage: "xmark") { viewModel.dismissError() }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .padding(6)
              .help("Dismiss")
          }
      }
      Picker("", selection: $mode) {
        ForEach(GitPanelMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      // Switches panes, so tabs on macOS 27 (segmented before).
      .paneSwitcherStyle()
      .labelsHidden()
      // Leading and natural width: the tabs do not stretch across the pane.
      .fixedSize()
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding([.horizontal, .bottom], 8)
      .onChange(of: mode) { _, newMode in
        if newMode == .history { Task { await viewModel.refreshLog() } }
      }
      // A rebuilt panel (new folder) that opens on History loads that folder's log.
      .task { if mode == .history { await viewModel.refreshLog() } }
      Group {
        switch mode {
        case .changes:
          if viewModel.isShowingCleanTree {
            ContentUnavailableView(
              "No Changes", systemImage: "checkmark.circle", description: Text("Working tree clean"))
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            VSplitView {
              GitChangesSidebar(viewModel: viewModel)
                .frame(minHeight: 120)
              GitDiffDetailView(selection: viewModel.selection, diff: viewModel.selectedDiff)
                .frame(minHeight: 120)
            }
          }
        case .history:
          GitHistoryView(viewModel: viewModel)
        }
      }
    }
  }

  /// Layout is `GitPanelHeader` (GitPanelCore, where its fit in the rail is tested): only the
  /// location and branch menus take the leftover width, and they middle-truncate.
  private var header: some View {
    GitPanelHeader(ahead: viewModel.branch.ahead, behind: viewModel.branch.behind) {
      if locations.count > 1 {
        GitLocationPicker(locations: locations, shown: shown, onShow: onShow)
      }
    } branch: {
      // No branch until git has said which: never a guessed "(detached)".
      if viewModel.branch.headName != nil {
        GitBranchMenu(viewModel: viewModel, locations: locations)
      }
    } trailing: {
      Button {
        Task { await viewModel.refreshStatus() }
      } label: {
        if viewModel.isRefreshing {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "arrow.clockwise")
        }
      }
      .buttonStyle(.borderless)
      .help("Refresh")
      .disabled(viewModel.isRefreshing)
      actionsMenu
    }
    // Never wider than the rail it is offered.
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .task { await viewModel.refreshBranches() }
    // The panel's only stash load: this header lives inside the per-folder identity
    // (`GitPanelRootView`), so a new folder loads its own stashes and the menu's count is right on
    // first open.
    .task { await viewModel.refreshStashes() }
  }

  /// Fetch, pull, and stash. Menu items show no tooltip, so each title says what it does.
  private var actionsMenu: some View {
    Menu {
      Button("Fetch") { Task { await viewModel.fetch() } }
        .disabled(viewModel.isBusy)
      Button("Pull (Fast-Forward Only)") { Task { await viewModel.pull() } }
        .disabled(viewModel.isBusy)
      Divider()
      Button("Stash Changes") { Task { await viewModel.stashPush() } }
        .disabled(viewModel.isBusy || !hasChangesToStash)
      Button(viewModel.stashes.isEmpty ? "Show Stashes…" : "Show Stashes (\(viewModel.stashes.count))…") {
        showStashes()
      }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    // `.borderlessButton` is soft-deprecated on the 27 SDK.
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Fetch, pull, and stash")
    // Anchored to the menu button, which stays on screen after its menu closes.
    .popover(isPresented: $isShowingStashes) {
      GitStashListPopover(viewModel: viewModel)
    }
  }

  private var hasChangesToStash: Bool {
    !viewModel.sections.staged.isEmpty || !viewModel.sections.unstaged.isEmpty || !viewModel.sections.untracked.isEmpty
  }

  private func showStashes() {
    Task { await viewModel.refreshStashes() }
    // Presented on the next run-loop turn, once the menu that chose it has closed.
    DispatchQueue.main.async { isShowingStashes = true }
  }

  /// System's colors in every theme, here and in the commit box: the panel sits in the window's
  /// sidebar, which the system owns (themes plan A14.1).
  private func errorBanner(_ message: String) -> some View {
    Text(message)
      .font(CockpitStyle.metadata)
      .foregroundStyle(SystemRoleStyle(.errorText))
      .lineLimit(3)
      .padding(8)
      .padding(.trailing, 16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(SystemRoleStyle(.gitErrorTint))
  }

  private var commitBar: some View {
    VStack(alignment: .leading, spacing: 6) {
      TextEditor(text: Binding(get: { viewModel.commitMessage }, set: { viewModel.commitMessage = $0 }))
        .font(CockpitStyle.row.monospaced())
        .frame(height: Self.commitBoxHeight)
        .overlay(alignment: .topLeading) {
          if viewModel.commitMessage.isEmpty {
            Text("Message")
              .font(CockpitStyle.row.monospaced())
              .foregroundStyle(SystemRoleStyle(.placeholderText))
              // The text view's line-fragment padding, so the placeholder sits where typing starts.
              .padding(.leading, 5)
              .allowsHitTesting(false)
          }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SystemRoleStyle(.separator)))
      HStack {
        Button("Commit") { Task { await viewModel.commit() } }
          .disabled(!viewModel.canCommit || viewModel.isBusy)
        Button("Push") { Task { await viewModel.push() } }
          .disabled(viewModel.isBusy)
        Spacer()
        if viewModel.isBusy {
          ProgressView().controlSize(.small)
        }
      }
    }
    .padding(8)
  }
}
