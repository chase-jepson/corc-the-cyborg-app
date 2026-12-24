import SwiftUI
import CommandOSShell
import SessionPaneCore
import ThemeCoreSwiftUI

/// The main window. The sidebar holds the open project's Files, Search and Git (`WorkspaceSidebar`);
/// the detail holds its sessions over the editor (`WorkspaceView`). Projects live in the window
/// title's menu (`ProjectMenu`: click the project name) and in the Project menu.
struct ContentView: View {
  @Environment(AppModel.self) private var model

  /// The open project's file model, shared by the sidebar's tree and search and the workspace's
  /// editor. `FileWorkspaceScope` (inside `WorkspaceView`) swaps in each project's own model, which
  /// keeps its tabs and unsaved edits while the app runs.
  @State private var files: FileWorkspaceViewModel? = nil
  /// Which sidebar tab shows, kept per window. Files on first launch.
  @SceneStorage("workspace.sidebarTab") private var sidebarTab = SidebarTab.files
  @State private var columnVisibility = NavigationSplitViewVisibility.all
  /// Agents waiting on you, per project (`ProjectAttention`), for the project menu's dots.
  @State private var waitingAgents: [ProjectContext.ID: Int] = [:]
  /// Same cadence as the grid headers, so a dot and its tile turn orange together.
  private static let attentionRefreshInterval = Duration.seconds(1)

  /// The Git panel must fit (its header is tested at 260); room for a long branch name at most.
  private static let sidebarMinimumWidth: CGFloat = 260
  private static let sidebarIdealWidth: CGFloat = 300
  private static let sidebarMaximumWidth: CGFloat = 420
  private static let sidebarDividerWidth: CGFloat = 1
  /// With no project open, or its folder missing, only the detail says so, with its buttons; the
  /// sidebar stays blank (owner default P7, polish wave 2 Q24). True repeats a notice in the sidebar.
  private static let sidebarRepeatsEmptyStates = false

  /// The narrowest window where the widest sidebar still leaves the workspace its minimum. (The split
  /// does not shrink the sidebar for it.)
  static let minimumWidth = sidebarMaximumWidth + sidebarDividerWidth + WorkspaceView.minimumWidth

  var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      sidebar
        .navigationSplitViewColumnWidth(
          min: Self.sidebarMinimumWidth, ideal: Self.sidebarIdealWidth, max: Self.sidebarMaximumWidth)
    } detail: {
      detail
        // The trailing items, pinned to the right edge from the detail column: a root item or flexible
        // space would sit beside the title after ⌘W and Window ▸ Corc the Cyborg (QA B3,
        // `TrailingToolbarItems`). Outside `detail`'s branches, so they are present in every state. But
        // the toolbar rebuilds the detail column's items together, and the session pane is keyed by the
        // project: every project switch (and a missing-folder flip, and a reopen) gives these two new
        // items. So they keep no state of their own that matters: their models live in `AppModel`, and
        // a notification click opens the Playbooks window from the app (`PlaybookNotificationRoute`).
        // An open Usage popover closes on a switch, which is fine for a navigation.
        .toolbar {
          TrailingToolbarItems {
            // Saved, scheduled audits: opens the Playbooks window. Never conditional, so it never
            // rebuilds the items beside it on its own.
            ToolbarItem {
              PlaybooksToolbarButton()
            }
            // The fullest plan window at a glance; the popover holds every account's rows.
            ToolbarItem {
              UsageToolbarButton(usage: model.usage)
            }
          }
        }
    }
    // Every project's agents, classified as the grid headers are.
    .task {
      while !Task.isCancelled {
        waitingAgents = ProjectAttention.waitingAgentCounts(
          of: model.agentLauncher?.allPanes ?? [], nowNanos: PaneClock.nowNanos())
        try? await Task.sleep(for: Self.attentionRefreshInterval)
      }
    }
    // The tree sees the folder go (or come back) at once, from its file-system events: check the
    // folders now rather than at the next poll, which runs only while Corc is active (QA pass 5 B6).
    .onChange(of: files?.missingFolderMessage != nil) { model.refreshMissingProjects() }
    // A tile's "Show Changes" (Sessions) and the Git panel's "Showing:" picker share this.
    .environment(model.gitPanelFocus)
    // The menu bar turns project switching off while this window has a sheet up.
    .background(HostWindowReader { model.mainWindowSheets.observe($0) })
    // The window's title is the project over its folder (the Window menu, Mission Control, VoiceOver);
    // the toolbar draws it as the project menu (`WindowTitleMenu`: macOS has no title menu of its own).
    .navigationTitle(title)
    .navigationSubtitle(subtitle)
    .windowTitleMenuReplacesTitle()
    .toolbar {
      // An agent waits in ANOTHER project: an orange dot beside the title, naming it. A new item for each
      // set of projects, so the toolbar sizes it to the new name (`RemeasuredToolbarItem`).
      if !waitingElsewhere.isEmpty {
        RemeasuredToolbarItem(key: waitingElsewhere.map(\.id), placement: .navigation) {
          WaitingElsewhereMenu(projects: waitingElsewhere, waitingAgents: waitingAgents)
        }
      }
      // Click the project name for the recent projects (`ProjectMenu`).
      if #available(macOS 26, *) {
        WindowTitleMenu(title: title, subtitle: subtitle, help: "Switch project") {
          ProjectMenu(waitingAgents: waitingAgents)
        }
      }
      // Nothing that sits at the trailing edge: it comes from the detail column (above).
    }
  }

  private var title: String {
    model.selectedProject?.name ?? "Corc the Cyborg"
  }

  private var subtitle: String {
    model.selectedProject?.displayPath(home: NSHomeDirectory()) ?? ""
  }

  /// Recent projects other than the open one with an agent waiting, in recents order.
  private var waitingElsewhere: [ProjectContext] {
    let ids = ProjectAttention.waitingElsewhere(
      waitingAgents, open: model.selection, order: model.recentProjects.map(\.id))
    return ids.compactMap { id in model.recentProjects.first { $0.id == id } }
  }

  private var presentation: MissingFolderPresentation? {
    guard let project = model.selectedProject else { return nil }
    return MissingFolderPresentation.decide(
      isMissing: model.isMissing(project),
      // Read only when missing: it observes every open tab's edits.
      hasUnsavedEdits: model.isMissing(project) && FileWorkspaceViewModel.hasUnsavedEdits(in: project.id))
  }

  /// The open project's Files / Search / Git; a moment's spinner until its file model is built. Blank
  /// while no project is open or its folder is missing: the detail says which.
  @ViewBuilder
  private var sidebar: some View {
    if let project = model.selectedProject {
      if presentation == .missingFolderView {
        emptySidebar(
          ContentUnavailableView(
            "Folder Not Found", systemImage: "folder.badge.questionmark",
            description: Text("Its files and Git show here once the folder is back.")))
      } else if let files, files.project.id == project.id {
        WorkspaceSidebar(tab: $sidebarTab, files: files, git: model.gitPanel?.gitPanel(for: project))
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    } else {
      emptySidebar(
        ContentUnavailableView(
          "No Project Open", systemImage: "folder", description: Text("Open a project to see its files.")))
    }
  }

  /// Blank, unless `sidebarRepeatsEmptyStates`. A constant, so the branch never flips at run time
  /// (and neither side holds state).
  @ViewBuilder
  private func emptySidebar(_ notice: some View) -> some View {
    if Self.sidebarRepeatsEmptyStates {
      notice
    } else {
      Color.clear
    }
  }

  @ViewBuilder
  private var detail: some View {
    if let project = model.selectedProject, let presentation {
      if presentation == .missingFolderView {
        MissingProjectView(project: project)
      } else {
        // One structure for both workspace cases, so the banner appearing never remounts the
        // workspace (and its unsaved tabs).
        VStack(spacing: 0) {
          if presentation == .workspaceWithMissingBanner {
            MissingFolderBanner(project: project)
          }
          WorkspaceView(project: project, files: $files, reveal: reveal)
            .environment(\.offersNewSessions, presentation.offersNewSessions)
        }
      }
    } else {
      EmptyProjectView()
    }
  }

  /// Brings a sidebar tab forward, showing the sidebar if it was hidden (Find in Project, New File…,
  /// a tile's Show Changes).
  private func reveal(_ tab: SidebarTab) {
    sidebarTab = tab
    if columnVisibility == .detailOnly {
      columnVisibility = .all
    }
  }
}

/// Shown when no project is selected.
struct EmptyProjectView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    ContentUnavailableView {
      Label("No Project Open", systemImage: "folder.badge.plus")
    } description: {
      Text("Open a folder to direct agents against it.")
    } actions: {
      Button("Open Project…") { model.openProjectViaPanel() }
        .buttonStyle(.borderedProminent)
    }
    .cockpitContentForeground()
  }
}
