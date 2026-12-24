import SwiftUI
import AppKit
import CommandOSShell
import SessionPaneCore
import SettingsCore

/// The app shell's state: which projects Chase has opened (persisted as recents), which is selected,
/// and the seam conformers the feature lanes inject. The shell renders a lane's conformer when present
/// and a placeholder when not — so the window is whole from day one and fills in as lanes land.
@MainActor
@Observable
final class AppModel {
  private let recentsKey = "commandos.recentProjectPaths"
  /// The project open at the last quit, reopened at launch (`RecentProjects.launchSelection`).
  private let lastOpenKey = "commandos.lastOpenProjectPath"
  private let maxRecents = 12

  private(set) var recentProjects: [ProjectContext] = []
  /// Changed only through `select(_:)`, `open(_:)` and `removeRecent(_:)`. A switch asks nothing: each
  /// project keeps its editor tabs, unsaved edits included (owner ruling 2026-10-01). Removing a project
  /// asks about its unsaved tabs BEFORE anything changes (`ProjectRemovalGuard`).
  private(set) var selection: ProjectContext.ID? {
    didSet {
      guard selection != oldValue else { return }
      AppDefaults.store.set(selection, forKey: lastOpenKey)
    }
  }
  /// Recents whose folder was missing at the last check. Checked off the main thread — a stale network
  /// mount can block a stat — at launch and whenever the app becomes active.
  private(set) var missingProjectIDs: Set<ProjectContext.ID> = []
  /// Own copies' repository folders that were missing at the last check, by the same check: such a
  /// copy's agent can't relaunch (`MissingFolderLaunchGate.relaunchBlockedReason`). One poll for both,
  /// only while Corc is active (review-lows LOW-1).
  private(set) var missingRepositoryFolders: Set<String> = []
  /// One missing-folder check at a time; results older than the last recents change are dropped.
  @ObservationIgnored private var missingChecks = MissingFolderCheckQueue()
  /// Launch waits for the first check before it opens a project.
  @ObservationIgnored private var isLaunchSelectionPending = false
  /// While Corc is active, re-checks the recents' folders every few seconds, so a folder renamed
  /// or deleted meanwhile shows as missing (`MissingFolderPoll`). `AppDelegate` turns it on and off
  /// with activation; a snapshot run never starts it.
  @ObservationIgnored private(set) var missingFolderPoll: MissingFolderPoll?

  /// The shared real-login-environment provider. Both the session launcher (WS-B) and the git panel
  /// (WS-D) build their child-process environments from this — layering per-subscription overrides
  /// (CLAUDE_CONFIG_DIR / CODEX_HOME) on top — so a child process sees the user's real PATH/HOME/profile.
  let launchEnvironment: ProcessLaunchEnvironment
  /// `launchEnvironment`'s answer once the login shell has given it; nil until then. Views read this,
  /// never `launchEnvironment` itself: it is observed, so a Settings tab open meanwhile updates when the
  /// answer comes — and again when a second try at a slow login shell ends — and reading it never
  /// waits (a read of `launchEnvironment` blocks until the first answer).
  private(set) var launchEnvironmentAnswer: UserEnvironmentResolution?

  // Seam conformers (WS-B/C/D/E). Optional: nil renders a labeled placeholder in that slot.
  var sessionHost: (any SessionPaneHosting)?
  var fileWorkspace: (any FileWorkspaceProviding)?
  var gitPanel: (any GitPanelProviding)?
  var orchestration: (any OrchestrationBridge)?
  /// Playbooks, saved and scheduled audits (`App/Sources/Playbooks/`). `AppDelegate` starts it after
  /// launch and stops it on quit.
  var playbooks: (any PlaybooksProviding)?
  /// WS-E live-agent launch service (not a seam conformer — the minimal v1 affordance reaches it
  /// directly rather than through a new shell-wide protocol).
  var agentLauncher: AgentLauncher?
  /// Agent automation (core-three): rotation, messages, limits and failover, behind one seam. The pane
  /// menu, the banners and the Agents sheet reach it here. nil in a snapshot run.
  private(set) var automation: AgentAutomationController?
  /// Corc's services (step 6): the panel, the asks, the bubble, typed questions and sounds. Inert stubs until
  /// the U-lanes fill them in `App/Sources/Corc/`. Set once by `wireLaneConformers`; nil only before it runs.
  private(set) var corc: CorcServices?
  /// Live usage per account (off until Chase turns it on). Built here, started at launch, and handed
  /// to the New Session popover and the Agents… sheet (routing advice, S4) and read by the toolbar's
  /// Usage popover (S3).
  let usage: UsageStore
  /// The app's one settings store (Settings window, launch defaults, waiting alerts). Views reach it
  /// here, through the environment.
  let settings = SettingsStore.shared
  /// The app theme (System or a UseAI theme), resolved with the editor theme and the macOS appearance.
  /// Every window's root reads it (`ThemedWindowRoot`); terminals and the editor follow it.
  let theme: ThemeController
  /// "Waiting on you" notifications for every agent, whichever surface launched it — started at launch.
  @ObservationIgnored private var waitingAlerts: WaitingAlertMonitor?
  /// The panes the menu bar icon reads; the waiting monitor's poll fills it (#85).
  let menuBarPanes = MenuBarPaneList()
  /// Which folder each project's Git panel shows (your folder or an agent's copy) — shared by the
  /// panel's picker and the tiles' "Show changes" through the environment (`WorkspaceView`).
  let gitPanelFocus = GitPanelFocus()
  /// Whether the workspace window has a sheet up: the menu commands that would switch the project or
  /// open another sheet stay off meanwhile.
  let mainWindowSheets = MainWindowSheets()

  var selectedProject: ProjectContext? {
    guard let selection else { return nil }
    return recentProjects.first { $0.id == selection }
  }

  /// A normal launch passes nothing. A snapshot run (`Snapshot/`) passes a fixed `launchEnvironment`
  /// instead of the login shell's, and `startsBackgroundServices: false`: no notifications (so no
  /// permission prompt), no usage polling, no Codex CLI probe.
  init(launchEnvironment: ProcessLaunchEnvironment? = nil, startsBackgroundServices: Bool = true) {
    // First: everything after this may read the data folder. The data folder's one move runs here (plan §4.2) …
    let dataFolder = Self.resolveDataFolder()
    // … then the one-time switch to the Corc theme, from the move's record, before the theme is read (§4.9).
    Self.switchThemeOnce(after: dataFolder)
    #if DEBUG
      // A Debug run's Codex test home (CX0): checked here, before anything reads it or starts a child.
      AgentToolchainConfiguration.installCodexTestHomeCheck()
    #endif
    self.launchEnvironment =
      launchEnvironment
      ?? ProcessLaunchEnvironment(
        resolver: LoginShellEnvironmentResolver(), pinned: AgentToolchainConfiguration.pinnedLaunchEnvironment)
    usage = UsageStore(launchEnvironment: self.launchEnvironment)
    // A snapshot run sets the appearance for each shot itself.
    theme = ThemeController(settings: SettingsStore.shared, drivesAppAppearance: !SnapshotMode.isActive)
    let paths = AppDefaults.store.stringArray(forKey: recentsKey) ?? []
    recentProjects = paths.map { ProjectContext(url: URL(fileURLWithPath: $0)) }
    // Tab lists remembered for projects no longer in Recents are forgotten.
    FileWorkspaceViewModel.keepOnly(Set(recentProjects.map(\.id)))
    wireLaneConformers(startsBackgroundServices: startsBackgroundServices)
    TerminalThemeState.follow(theme)
    // Opens the project open at the last quit (or the most recent one) whose folder is there once the
    // off-main check is back. A missing one is not opened (no error) and stays in recents: it may be on
    // a drive that is not connected.
    refreshMissingProjects(selectingAtLaunch: true)
    missingFolderPoll = MissingFolderPoll { [weak self] in self?.refreshMissingProjects() }
    publishLaunchEnvironmentAnswer()
  }

  /// Fills `launchEnvironmentAnswer`: at once for a given environment (a snapshot run), else when the
  /// resolver answers — then, if a second try at a slow login shell runs, again when it ends (owner
  /// ruling R4). The first wait runs on a thread of its own, never main or the shared pool; the second
  /// holds no thread.
  private func publishLaunchEnvironmentAnswer() {
    if let answer = launchEnvironment.answer, answer.secondTry != .running {
      launchEnvironmentAnswer = answer
      return
    }
    Task { [weak self, launchEnvironment] in
      let answer = await launchEnvironment.resolution()
      self?.launchEnvironmentAnswer = answer
      guard answer.secondTry == .running else { return }
      let final = await launchEnvironment.finalResolution()
      self?.launchEnvironmentAnswer = final
    }
  }

  /// THE single wiring spot for feature-lane conformers (owned by the integration lane). As each lane
  /// merges to main, add exactly ONE line here. Each conformer takes the shared `launchEnvironment`
  /// (and its own libraries) as init parameters — child processes must inherit the user's real env.
  /// A slot left unwired renders its placeholder pane.
  private func wireLaneConformers(startsBackgroundServices: Bool) {
    // Agent automation (core-three I1a): the hub every service shares, then ONE controller that builds
    // the services. A snapshot run gets none: no journals, no helper, no bridge.
    let automationHub = startsBackgroundServices
      ? AgentAutomationHub(
        settings: settings, launchEnvironment: launchEnvironment, toolchain: AgentToolchainConfiguration.current,
        dataFolder: CommandOSDataFolder.url, projectRoots: recentProjects.map(\.url))
      : nil
    // ONE agent launcher, shared by the Sessions pane and the "Agents…" sheet, so every agent is
    // tracked and persisted for relaunch whichever surface launched it.
    let agentLauncher = AgentLauncher(
      launchEnvironment: launchEnvironment, probesCodexAtLaunch: startsBackgroundServices,
      automation: automationHub?.planner) // WS-E live launch
    self.agentLauncher = agentLauncher
    automationHub?.launcher = agentLauncher
    automationHub?.usage = usage
    // A rotation's adopted successor: its view drops its answers to what the staged terminal answered (I28).
    agentLauncher.adoptedSuccessorReplay = TerminalViewStore.shared
    automation = automationHub.map(AgentAutomationController.init(hub:))
    let waitingAlerts = WaitingAlertMonitor(
      agentLauncher: agentLauncher, settings: settings, shownProjectID: { [weak self] in self?.selection },
      automationTurns: automationHub?.turnOrigins)
    waitingAlerts.menuBarPanes = menuBarPanes
    self.waitingAlerts = waitingAlerts
    // A rotation notifies about a pane only while it is off screen, by the waiting alerts' own answer (Q118).
    automation?.rotation.panesOnScreen = { [weak waitingAlerts] in waitingAlerts?.panesOnScreen() }
    if startsBackgroundServices {
      AgentNoticePresenter.install() // agent alarms show even while Corc is frontmost
      waitingAlerts.start()
      usage.start() // polls nothing until usage is turned on
      automation?.start() // checks the CLIs; the services start (F2–F5)
    }
    let sessions = SessionsLane(
      launchEnvironment: launchEnvironment, agentLauncher: agentLauncher, waitingAlerts: waitingAlerts,
      usage: usage, recentProjectFolders: { [weak self] in self?.recentProjects.map(\.url.path) ?? [] }) // WS-B
    sessionHost = sessions
    fileWorkspace = FileWorkspace(environment: launchEnvironment)      // WS-C (App/Sources/Files/)
    gitPanel = GitPanel(environment: launchEnvironment, agentLauncher: agentLauncher) // WS-D (App/Sources/Git/)
    orchestration = OrchestrationBridgeService(automation: automationHub) // WS-E (App/Sources/Orchestration/)
    // Playbooks (App/Sources/Playbooks/). A snapshot run gets the fixed stand-in: no scan, no run, no
    // scheduler lock, no notification.
    playbooks = startsBackgroundServices
      ? PlaybookService(
        launchEnvironment: launchEnvironment, usage: usage,
        recentProjects: { [weak self] in self?.recentProjects ?? [] })
      : FakePlaybooks()
    // Corc (App/Sources/Corc/): the ONE Corc line here. Its stubs hold these dependencies; U-lanes never edit this file.
    corc = CorcServices(
      dependencies: CorcDependencies(
        settings: settings, launchEnvironment: launchEnvironment, agentLauncher: agentLauncher,
        automation: automation, playbooks: playbooks, usage: usage, waitingAlerts: waitingAlerts,
        focusPane: { [weak sessions] in sessions?.requestFocus($0, in: $1) }, projects: { [weak self] in self?.recentProjects ?? [] },
        selectProject: { [weak self] in self?.select($0) }, openProject: { [weak self] in self?.open($0) },
        isLive: startsBackgroundServices))
  }

  /// Present a folder picker and open the chosen folder as a project.
  func openProjectViaPanel() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Open Project"
    panel.message = "Choose a project folder to direct agents against"
    if panel.runModal() == .OK, let url = panel.url {
      open(url)
    }
  }

  /// The project menu's selection. The project left keeps its tabs and unsaved edits for when it comes
  /// back; nothing is saved or asked. Its folder may have gone meanwhile, so the folders are checked again.
  func select(_ requested: ProjectContext.ID?) {
    guard requested != selection else { return }
    selection = requested
    refreshMissingProjects()
  }

  /// Open a folder as a project: move it to the front of recents, persist, and select it. Past the
  /// recents cap the oldest projects drop off, never one whose tabs hold unsaved edits.
  func open(_ url: URL) {
    let project = ProjectContext(url: url)
    missingProjectIDs.remove(project.id)
    missingChecks.invalidate()
    recentProjects.removeAll { $0.id == project.id }
    recentProjects.insert(project, at: 0)
    recentProjects = RecentProjects.capped(
      recentProjects, limit: maxRecents,
      keeping: FileWorkspaceViewModel.projectIDsWithUnsavedEdits.union([project.id]))
    persistRecents()
    selection = project.id
    // Corc's own data never lands inside a project (core-three §3.7).
    automation?.hub.projectOpened(url)
  }

  /// Whether a recent project's folder was missing at the last check — moved, deleted, or on a drive
  /// that is not connected. Reads the cached check; never touches the disk.
  func isMissing(_ project: ProjectContext) -> Bool {
    missingProjectIDs.contains(project.id)
  }

  /// Re-checks every recent's folder, and every Own copy's repository folder, off the main thread —
  /// one check at a time (`MissingFolderCheckQueue`). `selectingAtLaunch`: then open the most recent
  /// project whose folder is there, unless one was chosen meanwhile.
  func refreshMissingProjects(selectingAtLaunch: Bool = false) {
    if selectingAtLaunch { isLaunchSelectionPending = true }
    guard let generation = missingChecks.request() else { return }
    startMissingCheck(generation)
  }

  /// The stats run on a thread of their own, never the shared pool: a stat on a stale network mount
  /// blocks its thread (review-lows LOW-1).
  private func startMissingCheck(_ generation: Int) {
    let projects = recentProjects
    let repositories = copyRepositoryFolders
    Task { [weak self] in
      let missing = await OwnThread.run {
        (projectIDs: RecentProjects.missing(projects),
         repositories: MissingFolderLaunchGate.missingFolders(among: repositories))
      }
      self?.finishMissingCheck(generation, missing: missing.projectIDs, missingRepositories: missing.repositories)
    }
  }

  /// The repository folders of every agent's Own copy still in a grid: running, or exited and offering
  /// Relaunch.
  private var copyRepositoryFolders: Set<String> {
    guard let agentLauncher else { return [] }
    return Set(agentLauncher.allPanes.compactMap { agentLauncher.worktree(of: $0.id)?.repositoryToplevel })
  }

  private func finishMissingCheck(
    _ generation: Int, missing: Set<ProjectContext.ID>, missingRepositories: Set<String>
  ) {
    let (apply, next) = missingChecks.finished(started: generation)
    if apply {
      missingProjectIDs = missing
      if missingRepositories != missingRepositoryFolders { missingRepositoryFolders = missingRepositories }
      if isLaunchSelectionPending {
        isLaunchSelectionPending = false
        if selection == nil {
          selection = RecentProjects.launchSelection(
            recentProjects, missing: missing, lastOpen: AppDefaults.store.string(forKey: lastOpenKey))
        }
      }
    }
    if let next { startMissingCheck(next) }
  }

  /// Removes a project from Recents, with its remembered editor tabs. Asks about their unsaved edits
  /// before anything changes; Cancel removes nothing. Removing the open project switches to the next.
  func removeRecent(_ project: ProjectContext) {
    guard ProjectRemovalGuard.allowsRemoving([project.id]) else { return }
    if selection == project.id {
      selection = recentProjects.first { $0.id != project.id }?.id
    }
    recentProjects.removeAll { $0.id == project.id }
    missingProjectIDs.remove(project.id)
    missingChecks.invalidate()
    FileWorkspaceViewModel.discard(project.id)
    persistRecents()
  }

  /// The recents Clear Recent Projects keeps: the open project, and every project with a running shell
  /// or agent (owner call 2026-09-30). Read now, from the live sessions.
  var recentsKeptWhenClearing: [ProjectContext] {
    RecentProjects.keptWhenClearing(
      recentProjects, open: selection, withRunningSessions: projectIDsWithRunningSessions())
  }

  /// Settings ▸ General ▸ Clear Recent Projects: forgets every recent but `recentsKeptWhenClearing`,
  /// with their remembered editor tabs — after asking about any unsaved edits in them (Cancel clears
  /// nothing). The open project stays open. Nothing on disk changes but what Save All writes.
  func clearRecentProjects() {
    let kept = recentsKeptWhenClearing
    let removed = recentProjects.map(\.id).filter { id in !kept.contains { $0.id == id } }
    guard ProjectRemovalGuard.allowsRemoving(removed) else { return }
    recentProjects = kept
    missingProjectIDs.formIntersection(kept.map(\.id))
    missingChecks.invalidate()
    removed.forEach(FileWorkspaceViewModel.discard)
    persistRecents()
  }

  /// Projects with a shell or agent pane whose process has not exited.
  private func projectIDsWithRunningSessions() -> Set<ProjectContext.ID> {
    let panes = ((sessionHost as? SessionsLane)?.shellPanes ?? []) + (agentLauncher?.allPanes ?? [])
    return Set(panes.filter { $0.activity.snapshot().exit == nil }.map(\.metadata.projectID))
  }

  /// Saves the recents, and lets go of the editor tabs of projects no longer in them (never unsaved ones).
  private func persistRecents() {
    AppDefaults.store.set(recentProjects.map(\.url.path), forKey: recentsKey)
    FileWorkspaceViewModel.keepOnly(Set(recentProjects.map(\.id)))
  }
}
