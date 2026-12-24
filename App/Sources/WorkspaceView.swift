import SwiftUI
import CommandOSShell
import SessionPaneCore
import ThemeCoreSwiftUI

/// The per-project cockpit: the live session panes over the editor. The editor folds away while no
/// file is open, so the sessions take the full height; opening a file brings it back. The files and
/// Git are the window's sidebar (`WorkspaceSidebar`, in `ContentView`); the file tree, search and
/// editor share one `FileWorkspaceViewModel`, built here per project (`FileWorkspaceScope`). Each slot
/// renders the injected lane conformer, or a labeled placeholder until that lane lands. The
/// orchestration bridge is prepared for the project on selection.
struct WorkspaceView: View {
  @Environment(AppModel.self) private var model
  let project: ProjectContext
  /// The window's file model (`ContentView`'s), so its sidebar shows the same tree and search.
  @Binding var files: FileWorkspaceViewModel?
  /// Brings a sidebar tab forward (Find in Project, New File…, a tile's Show Changes).
  let reveal: (SidebarTab) -> Void

  @State private var showingAgentLaunch = false
  /// The tab the Agents sheet opens on: Launch, or the tab Corc's bubble asked for (`AgentsSheetRequests`).
  @State private var agentsTab = AgentsSheet.Tab.launch
  /// The sessions/editor divider, kept per window.
  @SceneStorage("workspace.rowsFraction") private var rowsFraction = 0.7

  /// The narrowest the sessions and editor get; the window's minimum width is derived from it (see
  /// `ContentView.minimumWidth`).
  static let minimumWidth: CGFloat = 430
  /// Sessions over the editor. 220 keeps one full row of session cells; a grid that still does not
  /// fit scrolls (see `SessionGridView`).
  private static let rows = PaneSplit(leadingMinimum: 220, trailingMinimum: 120)

  var body: some View {
    FileWorkspaceScope(project: project, model: $files) { files in
      ResizableSplit(
        axis: .vertical, split: Self.rows, fraction: $rowsFraction,
        accessibilityLabel: "Sessions and editor divider",
        // The editor folds away while no file is open. Folding never rebuilds the sessions pane.
        isTrailingCollapsed: !files.hasOpenTabs
      ) {
        slot(model.sessionHost?.sessionPane(for: project), title: "Sessions", subtitle: "Live agent sessions")
      } trailing: {
        // The theme's text colors, inside the scope: the model it builds (open tabs, unsaved edits)
        // lives above this, so a theme switch rebuilds only the editor's views.
        EditorPaneView(model: files).cockpitContentForeground()
      }
      // Find ▸ Find in Project (⇧⌘F) brings Search forward. Keyed by the model: a project switch
      // brings a fresh model (count 0), which is not a request.
      .onChange(of: ModelKeyed(files, files.projectSearchRequests)) { old, new in
        if old.model == new.model { reveal(.search) }
      }
      // File ▸ New File… / New Folder… ask for the name in the tree: bring Files forward.
      .onChange(of: ModelKeyed(files, files.pendingNameOperation != nil)) { old, new in
        if old.model == new.model, new.value { reveal(.files) }
      }
    }
    .frame(minWidth: Self.minimumWidth)
    // "Show Changes" on an agent's tile brings Git forward, on that agent's copy — every time it is
    // chosen, and never because a project switch changed the copy shown.
    .onChange(of: model.gitPanelFocus.revealRequests) { reveal(.git) }
    .toolbar {
      // WS-E v1: the minimal live-agent launch affordance, reachable without disturbing the split
      // layout above (that layout is owned by WS-B/C/D's slots, not this lane). A monochrome symbol
      // with a label and a tooltip; Sessions ▸ Agents… opens the same sheet.
      if model.agentLauncher != nil {
        ToolbarItem {
          Button("Agents", systemImage: "person.2") { showingAgentLaunch = true }
            .help("Launch an agent, or see every agent session")
        }
      }
    }
    // On the workspace, not the toolbar button: the menu command must open it even while the button
    // sits in the toolbar's overflow menu.
    .sheet(isPresented: $showingAgentLaunch, onDismiss: { agentsTab = .launch }) {
      if let agentLauncher = model.agentLauncher {
        AgentsSheet(project: project, launcher: agentLauncher, usage: model.usage, initialTab: agentsTab)
      }
    }
    .focusedSceneValue(\.agentsSheet, model.agentLauncher == nil ? nil : $showingAgentLaunch)
    // The sheet belongs to the project it opened on: a switch from the Project menu (⌃⌘1–⌃⌘9) while
    // it shows closes it rather than retargeting it.
    .onChange(of: project.id) { showingAgentLaunch = false }
    // Corc's bubble asked for the sheet at a tab (step 6 U2: ✓ Show on a message).
    .onChange(of: AgentsSheetRequests.shared.pending, initial: true) { takeAgentsSheetRequest() }
    .task(id: project.id) {
      // WS-E seam: no-op until an orchestration bridge is injected.
      await model.orchestration?.prepare(for: project)
    }
  }

  /// The pending request for this project, taken once: the sheet opens at its tab unless a sheet is already up.
  private func takeAgentsSheetRequest() {
    guard let tab = AgentsSheetRequests.shared.take(for: project.id, at: Date()) else { return }
    guard model.agentLauncher != nil, !model.mainWindowSheets.isSheetUp else { return }
    agentsTab = tab
    showingAgentLaunch = true
  }

  /// A lane's view, or its labeled placeholder until that lane lands. No title strip: the toolbar and
  /// the grid's cells say what the region is.
  @ViewBuilder
  private func slot(_ content: AnyView?, title: String, subtitle: String) -> some View {
    if let content {
      content
    } else {
      // The theme's text colors (A14.2) for the placeholder; a lane's view applies them inside its own
      // root, below the `@State` it keeps across a theme switch (`CockpitContentForeground`).
      PlaceholderPane(title: title, subtitle: subtitle).cockpitContentForeground()
    }
  }
}

/// A value together with the model it was read from, so a change of model is not taken for a change
/// of the value.
private struct ModelKeyed<Value: Equatable>: Equatable {
  let model: ObjectIdentifier
  let value: Value

  init(_ model: AnyObject, _ value: Value) {
    self.model = ObjectIdentifier(model)
    self.value = value
  }
}

/// A request to open the Agents sheet at a tab from outside the workspace window: Corc's bubble, ✓ Show on a message
/// (step 6 U2; plan §4.4 `.openMessages`). The workspace showing `projectID` takes it once; a request older than
/// `lifetime` is dropped, so it never pops the sheet up long after the click.
@MainActor
@Observable
final class AgentsSheetRequests {
  struct Request: Equatable {
    let projectID: ProjectContext.ID
    let tab: AgentsSheet.Tab
    let at: Date
  }

  static let shared = AgentsSheetRequests()
  static let lifetime: TimeInterval = 5

  private(set) var pending: Request?

  func open(_ tab: AgentsSheet.Tab, projectID: ProjectContext.ID, at now: Date) {
    pending = Request(projectID: projectID, tab: tab, at: now)
  }

  /// The pending request's tab when it is for `projectID` and still fresh; it is taken (or dropped when stale).
  func take(for projectID: ProjectContext.ID, at now: Date) -> AgentsSheet.Tab? {
    guard let request = pending, request.projectID == projectID else { return nil }
    pending = nil
    return now.timeIntervalSince(request.at) < Self.lifetime ? request.tab : nil
  }
}
