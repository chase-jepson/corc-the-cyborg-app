import SwiftUI
import CommandOSShell
import GitPanelCore
import SessionPaneCore
import WorktreeCore

/// WS-D's `GitPanelProviding` conformer. Thin by design: it owns nothing but the shared runner and
/// a way to read the saved agent sessions (for the "Showing:" list of agents' copies; the root view
/// adds the playbook runs' copies, O7) — all status/diff parsing and grouping is `GitPanelCore`, the
/// location list is `GitPanelLocations`, and all layout is `GitPanelView`.
struct GitPanel: GitPanelProviding {
  private let runner: GitCommandRunning
  /// git in the C locale, for checks that read git's words (`GitRepositoryProbe`).
  private let probe: GitRepositoryProbe
  private let agentLauncher: AgentLauncher

  init(environment: ProcessLaunchEnvironment, agentLauncher: AgentLauncher) {
    self.runner = GitCommandRunner(launchEnvironment: environment)
    self.probe = GitRepositoryProbe(launchEnvironment: environment)
    self.agentLauncher = agentLauncher
  }

  func gitPanel(for project: ProjectContext) -> AnyView {
    AnyView(GitPanelRootView(project: project, runner: runner, probe: probe, savedCopies: { [agentLauncher] in
      try Self.savedCopies(agentLauncher.previousDescriptors())
    }))
  }

  nonisolated private static func savedCopies(_ descriptors: [AgentSessionDescriptor]) -> [SavedCopy] {
    descriptors.compactMap { descriptor in
      descriptor.worktree.map {
        SavedCopy(
          projectID: descriptor.project.id, branch: $0.branch, worktreePath: $0.path,
          launchDirectory: $0.launchDirectory)
      }
    }
  }
}

/// Owns the `GitPanelViewModel`'s lifetime via `@State` so it survives the shell re-evaluating
/// `gitPanel(for:)` on every body pass (SwiftUI keeps `@State` across re-renders of the SAME view
/// identity; only a change of the folder shown tears down and rebuilds it).
///
/// The folder shown is your folder unless the "Showing:" picker or a tile's "Show changes" chose an
/// agent's copy (`GitPanelFocus`). Every choice is checked against the live `GitPanelLocations` list,
/// re-read on a slow timer and whenever the choice changes; a copy that is gone falls back to your
/// folder, and the stale choice is forgotten.
///
/// Auto-refresh triggers (headed-QA finding: the panel showed stale status after a commit made
/// outside the app — a terminal push, or a file saved in the editor): the view model's own FSEvents
/// watch (started/stopped alongside its lifetime below), the scene becoming active again, and the
/// panel reappearing. All three ultimately call `refreshStatus()`, which never touches
/// `commitMessage` — so none of them can overwrite a commit message the user is mid-typing.
struct GitPanelRootView: View {
  let project: ProjectContext
  let runner: GitCommandRunning
  let probe: GitRepositoryProbe
  let savedCopies: @Sendable () throws -> [SavedCopy]

  /// How often the "Showing:" list is re-read while nothing else asks for it.
  private static let locationRefreshInterval = Duration.seconds(10)
  /// The longest wait between re-reads while `git worktree list` keeps failing.
  private static let maxLocationRefreshInterval = Duration.seconds(60)

  @Environment(GitPanelFocus.self) private var focus: GitPanelFocus?
  /// Its Playbooks service: a playbook run's copy (running or kept) is listed like an agent's (O7).
  @Environment(AppModel.self) private var app
  /// The last loaded list and the choice resolved against it — computed off the main actor (it reads
  /// the saved sessions file and resolves real paths), never on a body pass.
  @State private var loaded: LoadedLocations?
  @State private var viewModel: GitPanelViewModel?
  /// Bumped when the copy shown stops working (its `git status` fails), to re-check the list now.
  @State private var reloadNonce = 0
  /// Changes / History when there is no `GitPanelFocus` to keep it.
  @State private var localMode: GitPanelMode = .changes
  @Environment(\.scenePhase) private var scenePhase

  /// This project's loaded list — never another project's that is still in `@State`.
  private var current: LoadedLocations? {
    loaded?.projectID == project.id ? loaded : nil
  }

  /// Your folder alone until this project's list has loaded.
  private var locations: [GitPanelLocation] {
    current?.locations ?? GitPanelLocations.yourFolderOnly(projectDirectory: project.url.path)
  }

  private var shown: GitPanelLocation {
    current?.shown ?? locations[0]
  }

  private var mode: Binding<GitPanelMode> {
    Binding(
      get: { focus?.mode(for: project.id) ?? localMode },
      set: { newMode in
        if let focus { focus.setMode(newMode, for: project.id) } else { localMode = newMode }
      })
  }

  private var requested: String? {
    focus?.directory(for: project.id)
  }

  /// Your folder is `project.url` itself, so the panel behaves exactly as before for it.
  private var directory: URL {
    shown.isYourFolder ? project.url : URL(fileURLWithPath: shown.directory, isDirectory: true)
  }

  /// The view model for the folder shown now. `.task(id: directory)` swaps it in after the render
  /// that changed the folder, so for that one render the old folder's model (perhaps "No Changes")
  /// must not stand in for the new one.
  private var currentViewModel: GitPanelViewModel? {
    viewModel?.directory == directory ? viewModel : nil
  }

  var body: some View {
    Group {
      if let viewModel = currentViewModel, viewModel.isDirectoryMissing {
        ContentUnavailableView(
          "Folder Not Found", systemImage: "folder.badge.questionmark",
          description: Text(GitPanelErrorText.missingFolder(directory)))
      } else if let viewModel = currentViewModel, viewModel.isNotARepository {
        ContentUnavailableView(
          "Not a Git Repository", systemImage: "folder",
          description: Text(GitPanelErrorText.notARepository(directory)))
      } else if let viewModel = currentViewModel {
        GitPanelView(viewModel: viewModel, locations: locations, shown: shown, onShow: show, mode: mode)
          // A new folder is a new view model: give the panel a new identity so its own loads
          // (branches, stashes, history) run again instead of keeping the last folder's.
          .id(ObjectIdentifier(viewModel))
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // No theme text colors: the panel sits in the window's sidebar, which the system draws in every
    // theme (themes plan A14.1). Nothing here branches on the theme, so a switch keeps its view model.
    .task(id: directory) {
      viewModel?.stop()
      viewModel = makeViewModel(for: directory, isCopy: !shown.isYourFolder)
      viewModel?.start()
      await viewModel?.refreshStatus()
    }
    .task(id: LocationsKey(projectID: project.id, requested: requested, nonce: reloadNonce)) {
      await pollLocations()
    }
    .onDisappear { viewModel?.stop() }
    .onAppear { Task { await viewModel?.refreshStatus() } }
    .onChange(of: scenePhase) { _, newPhase in
      if newPhase == .active { Task { await viewModel?.refreshStatus() } }
    }
  }

  /// Seeds the typed commit message kept for this folder, and keeps it there as it changes.
  private func makeViewModel(for directory: URL, isCopy: Bool) -> GitPanelViewModel {
    let model = GitPanelViewModel(directory: directory, runner: runner, probe: probe)
    let key = CommitDrafts.key(projectID: project.id, directory: directory.path)
    if let focus {
      model.commitMessage = focus.draft(for: key)
      model.onCommitMessageChange = { focus.setDraft($0, for: key) }
    }
    // A copy that stops working was probably removed: re-check the list now, not in 10 s, so the
    // panel falls back to your folder. (Your folder is always listed, so nothing to re-check.)
    if isCopy {
      model.onRefreshFailed = { reloadNonce &+= 1 }
    }
    return model
  }

  /// Re-reads the list every 10 s. While `git worktree list` fails the wait doubles (up to 60 s);
  /// it stops only when the project folder is not in a git repository at all.
  private func pollLocations() async {
    var interval = Self.locationRefreshInterval
    while !Task.isCancelled {
      if await reloadLocations() {
        interval = Self.locationRefreshInterval
      } else {
        guard !Task.isCancelled, await isGitRepository() else { return }
        interval = min(interval * 2, Self.maxLocationRefreshInterval)
      }
      try? await Task.sleep(for: interval)
    }
  }

  private func isGitRepository() async -> Bool {
    (try? await runner.run(GitCommand.showToplevel(), in: project.url)) != nil
  }

  /// A picker choice comes from the current list, so it shows at once; the reload it triggers
  /// re-checks it.
  private func show(_ location: GitPanelLocation) {
    focus?.show(location.isYourFolder ? nil : location.directory, for: project.id)
    loaded = LoadedLocations(projectID: project.id, locations: locations, shown: location)
  }

  /// Re-reads the list and resolves the current choice. Returns whether `git worktree list` worked.
  private func reloadLocations() async -> Bool {
    let projectID = project.id
    let projectDirectory = project.url.path
    let requested = requested
    let listed = try? await runner.run(GitCommand.worktreeList(), in: project.url)
    let worktrees = listed.map { GitWorktreeListParser.parse($0.standardOutput) }
    let savedCopies = savedCopies
    // Playbook copies that can't be read are left out; the agents' copies still list.
    let playbookCopies = ((try? await app.playbooks?.worktreeCopies()) ?? []).map(\.savedCopy)
    let result = await Task.detached(priority: .utility) {
      let locations = GitPanelLocations.build(
        projectDirectory: projectDirectory, saved: Result { try savedCopies() + playbookCopies },
        // An empty listing means git's output was lost, not that there are no copies.
        listed: worktrees?.isEmpty == false ? worktrees : nil,
        directoryExists: SessionLauncher.isDirectory)
      return LoadedLocations(
        projectID: projectID, locations: locations,
        shown: GitPanelLocations.resolve(selected: requested, in: locations))
    }.value
    // A project switch or a new choice cancelled this load: its late result must not land.
    guard !Task.isCancelled else { return false }
    loaded = result
    // The chosen copy is gone: forget it, so a later copy reusing its folder isn't picked by itself.
    if requested != nil, result.shown.isYourFolder {
      focus?.show(nil, for: projectID)
    }
    return listed != nil
  }
}

private struct LoadedLocations: Sendable {
  let projectID: String
  let locations: [GitPanelLocation]
  let shown: GitPanelLocation
}

private struct LocationsKey: Hashable {
  let projectID: String
  let requested: String?
  let nonce: Int
}
