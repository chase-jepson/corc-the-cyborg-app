import SwiftUI
import GitPanelCore
import ThemeCoreSwiftUI

/// The SCM-sidebar list: conflicted / staged / unstaged / untracked sections, each row selectable
/// (drives the diff detail pane) and stageable/unstageable in place.
struct GitChangesSidebar: View {
  let viewModel: GitPanelViewModel

  var body: some View {
    List(selection: Binding(get: { viewModel.selection }, set: { viewModel.selection = $0 })) {
      section("Conflicted", changes: viewModel.sections.conflicted, staged: false)
      section("Staged Changes", changes: viewModel.sections.staged, staged: true)
      section("Changes", changes: viewModel.sections.unstaged, staged: false)
      untrackedSection
    }
    // Plain rows on the pane's own background: sidebar material belongs to the window's sidebar.
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
  }

  @ViewBuilder
  private func section(_ title: String, changes: [GitTrackedChange], staged: Bool) -> some View {
    if !changes.isEmpty {
      Section(title) {
        ForEach(changes, id: \.path) { change in
          GitTrackedChangeRow(change: change, staged: staged, viewModel: viewModel)
            .tag(GitFileSelection.tracked(path: change.path, staged: staged))
        }
      }
    }
  }

  @ViewBuilder
  private var untrackedSection: some View {
    if !viewModel.sections.untracked.isEmpty {
      Section("Untracked") {
        ForEach(viewModel.sections.untracked, id: \.self) { path in
          GitUntrackedRow(path: path, viewModel: viewModel)
            .tag(GitFileSelection.untracked(path: path))
        }
      }
    }
  }
}

private struct GitTrackedChangeRow: View {
  let change: GitTrackedChange
  let staged: Bool
  let viewModel: GitPanelViewModel

  // DESTRUCTIVE action — kept as a separate, deliberately-styled control (not adjacent to the
  // safe Stage/Unstage button) and gated behind an explicit confirmation dialog. Only offered for
  // the unstaged row: `GitCommand.discardChanges` reverts the worktree via `git restore`, which is
  // exactly what "discard" means for an unstaged edit but would silently do nothing useful to a
  // purely-staged change (its worktree already matches the index).
  @State private var isConfirmingDiscard = false

  var body: some View {
    HStack {
      Text(statusLetter)
        .font(CockpitStyle.finePrint.monospaced())
        .foregroundStyle(.secondary)
        .frame(width: 14)
      Text((change.path as NSString).lastPathComponent)
        .lineLimit(1)
      Spacer()
      if !staged {
        Button {
          isConfirmingDiscard = true
        } label: {
          Image(systemName: "arrow.uturn.backward")
        }
        .buttonStyle(.plain)
        // System's red in every theme: the panel sits in the window's sidebar (A14.1).
        .foregroundStyle(SystemRoleStyle(.errorText))
        .help("Discard changes to \(change.path)")
        .confirmationDialog(
          "Discard changes to \((change.path as NSString).lastPathComponent)?",
          isPresented: $isConfirmingDiscard,
          titleVisibility: .visible
        ) {
          Button("Discard Changes", role: .destructive) {
            Task { await viewModel.discardChanges([change.path]) }
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text("This permanently discards your edits to this file. This can't be undone.")
        }
      }
      Button(staged ? "Unstage" : "Stage") {
        Task {
          if staged { await viewModel.unstage([change.path]) }
          else { await viewModel.stage([change.path]) }
        }
      }
      .buttonStyle(.plain)
      .font(CockpitStyle.row)
      .foregroundStyle(ThemeRoleStyle(.accent))
    }
    .help(change.path)
  }

  private var statusLetter: String {
    String(staged ? change.indexStatus.rawValue : change.worktreeStatus.rawValue)
  }
}

private struct GitUntrackedRow: View {
  let path: String
  let viewModel: GitPanelViewModel

  var body: some View {
    HStack {
      Text("U")
        .font(CockpitStyle.finePrint.monospaced())
        .foregroundStyle(.secondary)
        .frame(width: 14)
      Text((path as NSString).lastPathComponent)
        .lineLimit(1)
      Spacer()
      Button("Stage") { Task { await viewModel.stage([path]) } }
        .buttonStyle(.plain)
        .font(CockpitStyle.row)
        .foregroundStyle(ThemeRoleStyle(.accent))
    }
    .help(path)
  }
}
