import AppKit
import CommandOSShell
import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// The Playbooks window's content (plan §3.11): every recent project's playbooks in the sidebar, the
/// selected one's detail, the toolbar (Pause All Schedules, Add Starter Playbooks…), and the run a
/// notification click asks for (`runToReveal`).
struct PlaybooksWindow: View {
  let playbooks: any PlaybooksProviding
  @Environment(AppModel.self) private var model
  @Environment(\.openWindow) private var openWindow
  @State private var selection: PlaybookRow.ID?
  /// The run the detail pane shows; one of another playbook (or nil) shows the newest.
  @State private var runSelection: PlaybookRunRef?
  /// The project the Add Starter Playbooks sheet adds to, fixed when it opens.
  @State private var starterProject: ProjectContext?
  @State private var isConfirmingMoveAside = false
  @State private var failure: String?
  /// A revealed run no row lists yet, and the last scan when it came in: it waits for a newer scan.
  @State private var revealWait: PlaybookRevealWait<PlaybookRunRef>?
  /// The open project has starters to offer. False when the service offers none (before lane PB3 the
  /// service is empty), so the window never offers what it can't add.
  @State private var hasStarters = true

  static let startersUnavailable = "Starter playbooks aren't available in this build yet."
  /// How often the open window looks for edited playbook files (a few `lstat`s, no git): Edit Playbook
  /// ▸ ⌘S shows here within this long (QA pass 3 B2).
  static let fileCheckInterval: Duration = .seconds(3)
  /// This window, to bring it forward for a revealed run. A box, so setting it never redraws.
  @State private var host = HostWindowBox()

  var body: some View {
    let library = playbooks.library
    let groups = orderedGroups(library)
    NavigationSplitView {
      PlaybooksSidebar(groups: groups, selection: $selection)
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
    } detail: {
      // The theme's text colors reach the detail's parts from inside it (`PlaybookDetailView`), never
      // the sidebar (themes plan A14.2).
      detail(library, groups: groups)
    }
    .navigationTitle("Playbooks")
    .toolbar { toolbar(library) }
    .sheet(item: $starterProject) { project in
      AddStarterPlaybooksSheet(playbooks: playbooks, project: project)
    }
    .alert("Move aside and start fresh?", isPresented: $isConfirmingMoveAside) {
      Button("Move Aside and Start Fresh") { perform { try await playbooks.moveStateAside() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Corc renames state.json to state.json.unreadable-<date and time>. It never deletes it. Every "
          + "playbook then starts Off.")
    }
    .alert("Playbooks", isPresented: isShowingFailure, presenting: failure) { _ in
      Button("OK") {}
    } message: { message in
      Text(message)
    }
    .onAppear { playbooks.rescan() }
    // Ends when the window closes: SwiftUI cancels the task.
    .task { await followFileEdits() }
    .onChange(of: RevealState(run: playbooks.runToReveal, lastScanned: library.lastScanned), initial: true) {
      revealRequestedRun()
    }
    .onChange(of: groups.first?.playbooks.first?.id, initial: true) { selectFirstIfNone(groups) }
    // A row picked while a reveal is pending wins over the late reveal.
    .onChange(of: selection) { userSelectedRow() }
    .task(id: model.selection) { await checkStarters() }
    .background(HostWindowReader { [host] in host.window = $0 })
  }

  // MARK: Detail

  @ViewBuilder
  private func detail(_ library: PlaybookLibrary, groups: [PlaybookProjectGroup]) -> some View {
    VStack(spacing: 0) {
      PlaybookStatusBanner(library: library) { isConfirmingMoveAside = true }
        .cockpitContentForeground()
      if let group = groups.first(where: { $0.playbooks.contains { $0.id == selection } }),
        let row = group.playbooks.first(where: { $0.id == selection })
      {
        PlaybookDetailView(
          playbooks: playbooks, row: row, group: group, library: library, runSelection: $runSelection,
          routes: PlaybookRoutes(model: model, openWindow: openWindow), onFailure: { failure = $0 })
          .id(row.id)
      } else if groups.allSatisfy(\.playbooks.isEmpty) {
        emptyState
          .cockpitContentForeground()
      } else {
        ContentUnavailableView("Select a playbook", systemImage: "checklist")
          .cockpitContentForeground()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// No playbooks anywhere: what a playbook is, and the starters for the open project.
  private var emptyState: some View {
    ContentUnavailableView {
      Label("No playbooks yet", systemImage: "checklist")
    } description: {
      Text(
        "A playbook is a saved audit of a project: who reviews it, what to look at and when. It lives in the "
          + "project's .commandos/playbooks folder and starts Off.")
    } actions: {
      if let project = model.selectedProject, hasStarters {
        Button("Add Starter Playbooks…") { starterProject = project }
      } else {
        Text(model.selectedProject == nil ? "Open a project in the main window to add the starter playbooks." : Self.startersUnavailable)
          .foregroundStyle(.secondary)
      }
    }
  }

  // MARK: Toolbar

  @ToolbarContentBuilder
  private func toolbar(_ library: PlaybookLibrary) -> some ToolbarContent {
    ToolbarItem {
      Toggle(isOn: pauseAll(library)) {
        Label("Pause All Schedules", systemImage: "pause.circle")
      }
      .toggleStyle(.button)
      .help(
        library.isPauseAll
          ? "All schedules are paused. Run Now still works. Click to let them run again."
          : "Pause All Schedules: no scheduled run starts. Run Now still works.")
      // Nothing to pause without a playbook (it can still be turned off), and nothing changes while
      // the state can't be read.
      .disabled(
        library.unreadableState != nil || (!library.isPauseAll && library.projects.allSatisfy(\.playbooks.isEmpty)))
    }
    ToolbarItem(placement: .primaryAction) {
      Button("Add Starter Playbooks…", systemImage: "plus") { starterProject = model.selectedProject }
        .help(addStarterHelp)
        .disabled(model.selectedProject == nil || !hasStarters)
    }
  }

  private var addStarterHelp: String {
    guard let project = model.selectedProject else { return "Open a project in the main window to add the starter playbooks" }
    return hasStarters ? "Add the starter playbooks to \(project.name)" : Self.startersUnavailable
  }

  /// Asks the service what it would add to the open project. A failure keeps the entry: the sheet then
  /// shows why (for example, a missing starters bundle).
  private func checkStarters() async {
    guard let project = model.selectedProject else { return }
    if let options = try? await playbooks.starterOptions(for: project) {
      hasStarters = !options.isEmpty
    } else {
      hasStarters = true
    }
  }

  /// While the window is open, a playbook file edited anywhere (the main editor, another app, git)
  /// shows within `fileCheckInterval`. Every pass sleeps: a cancelled sleep throws at once and the
  /// loop ends, never spins.
  private func followFileEdits() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: Self.fileCheckInterval)
      guard !Task.isCancelled else { return }
      playbooks.rescanIfChanged()
    }
  }

  private func pauseAll(_ library: PlaybookLibrary) -> Binding<Bool> {
    Binding(
      get: { library.isPauseAll },
      set: { isPaused in perform { try await playbooks.setPauseAll(isPaused) } })
  }

  // MARK: Selection and reveal

  /// The open project first, then recents order (plan §3.11). A project with no playbooks is left out,
  /// unless its folder can't be read.
  private func orderedGroups(_ library: PlaybookLibrary) -> [PlaybookProjectGroup] {
    let shown = library.projects.filter { group in
      if case .unreadable = group.limit { return true }
      return !group.playbooks.isEmpty
    }
    let openID = model.selection
    return shown.filter { $0.project.id == openID } + shown.filter { $0.project.id != openID }
  }

  private func selectFirstIfNone(_ groups: [PlaybookProjectGroup]) {
    guard selection == nil, playbooks.runToReveal == nil, revealWait == nil else { return }
    selection = groups.first?.playbooks.first?.id
  }

  /// A notification click's run (`PlaybookReveal`): select its playbook (in a group that can run it —
  /// a read-only copy's rows share its key) and the run, then clear the request. A run the library
  /// does not list yet is taken: the window waits for a scan newer than the request, even after the
  /// route's timer clears the request; if that scan lists no such playbook, the wait is dropped.
  private func revealRequestedRun() {
    let library = playbooks.library
    let rows = library.projects.lazy.filter { $0.limit != .copyOfListedRepository }.flatMap(\.playbooks)
    let step = PlaybookReveal.step(
      requested: playbooks.runToReveal, waiting: revealWait,
      isListed: { run in rows.contains { $0.key == run.playbook } }, lastScanned: library.lastScanned)
    switch step {
    case .idle, .keepWaiting:
      return
    case .wait(let run, let since):
      revealWait = PlaybookRevealWait(run: run, lastScanned: since)
      playbooks.rescan()
    case .drop:
      revealWait = nil
      if playbooks.runToReveal != nil { playbooks.reveal(nil) }
      selectFirstIfNone(orderedGroups(library))
    case .show(let run):
      revealWait = nil
      selection = rows.first { $0.key == run.playbook }?.id
      runSelection = run
      if playbooks.runToReveal != nil { playbooks.reveal(nil) }
      if !SnapshotMode.isActive { host.window?.makeKeyAndOrderFront(nil) }
    }
  }

  /// A selection change the window did not make itself: `.show` clears the pending reveal before it
  /// selects, and `selectFirstIfNone` runs only when nothing is pending.
  private func userSelectedRow() {
    guard PlaybookReveal.afterUserSelection(requested: playbooks.runToReveal, waiting: revealWait) == .drop else {
      return
    }
    revealWait = nil
    if playbooks.runToReveal != nil { playbooks.reveal(nil) }
  }

  // MARK: Errors

  private var isShowingFailure: Binding<Bool> {
    Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        failure = error.localizedDescription
      }
    }
  }
}

/// What `revealRequestedRun` waits on: the request, and each finished scan.
private struct RevealState: Equatable {
  let run: PlaybookRunRef?
  let lastScanned: Date?
}

/// A window reference that SwiftUI does not observe.
@MainActor
final class HostWindowBox {
  weak var window: NSWindow?
}
