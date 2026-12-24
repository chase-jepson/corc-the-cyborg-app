import AgentStateCore
import CommandOSShell
import Foundation
import OrchestrationCore
import OSLog
import SessionAllocation
import SessionRotation
import SettingsCore

/// What every automation service shares (core-three I1a #5, A18c): the data folder, the banner board,
/// the per-agent registry (journals and arbiters), the launch planner, Settings ▸ Automation, the turn
/// origins (PF11) and the agent launcher. Built once by `AppModel`; each service takes it as its fixed
/// init dependency, so F2–F5 fill their bodies without touching `AppModel`. I1b and I1c add their
/// seams (the signals service, the injector, the successor launcher, the process directory) here.
@MainActor
final class AgentAutomationHub {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  /// Where the app keeps the helper (`project.yml`'s "Embed commandos-agent").
  static let helperRelativePath = "Contents/Helpers/commandos-agent"

  static var helperURL: URL {
    Bundle.main.bundleURL.appendingPathComponent(helperRelativePath, isDirectory: false)
  }

  let settings: SettingsStore
  let board = PaneAutomationBoard()
  let turnOrigins = AutomationTurnOrigins()
  /// Each pane's launch-time helpers (`LaunchTimeProcesses`): the rotation's scans leave them out.
  let launchProcesses = PaneLaunchProcesses()
  /// Each pane's direct children of its CLI, placed once for good (`ChildVerdicts`, lane-mark8 item 3): the tick's scan and a rotation's looks note and read the same ones.
  let childVerdicts = PaneChildVerdicts()
  let planner: AgentAutomationLaunchPlanner
  /// The data folder's layout (`CommandOSDataFolder.url`, or the Debug override); nil when its path
  /// can't be used. Use it only while `offReason` is nil: it is checked after launch.
  var layout: AgentDataLayout? { planner.layout }
  /// One journal and one arbiter per agent; nil with no usable data folder path.
  var registry: AgentAutomationRegistry? { planner.registry }
  /// Set by `AppModel` right after it builds the launcher (the launcher takes `planner`).
  weak var launcher: AgentLauncher?
  /// The app's usage (off until Chase turns it on), set by `AppModel`: the limit watch and failover read
  /// it for a limit's reset time and a target's room (F4, F5).
  weak var usage: UsageStore?
  /// The recent projects at launch; the data folder must lie outside every one (§3.7).
  private let projectRoots: [URL]
  /// The launch's data-folder check, run by `start` (MED-1); nil when the path itself was refused.
  private let launchCheck: AutomationStartGate.Check?
  /// Every live agent pane's signals, the keystroke tap, the input lock and the paused-version banners (I1b).
  private(set) lazy var signals = AgentSignalsService(hub: self)
  /// The only automation writer (I1b #3).
  private(set) lazy var injector = PaneInjector(signals: signals, registry: registry) { [unowned self] agent in
    automationUse(of: agent)
  }

  /// Nothing here reads the disk (review-i1a MED-1): automation stays off until `start`'s data-folder
  /// check passes on a thread of its own.
  init(
    settings: SettingsStore, launchEnvironment: ProcessLaunchEnvironment, toolchain: AgentToolchain, dataFolder: URL,
    helperURL: URL = AgentAutomationHub.helperURL, projectRoots: [URL]
  ) {
    self.settings = settings
    self.projectRoots = projectRoots
    var layout: AgentDataLayout?
    var startProblem: String?
    do {
      layout = try AgentDataLayout(dataFolder: dataFolder)
    } catch {
      startProblem = "Automation is off: \(error)"
    }
    planner = AgentAutomationLaunchPlanner(
      layout: layout, helperPath: helperURL.path, toolchain: toolchain, launchEnvironment: launchEnvironment,
      settings: settings.automation, startProblem: startProblem)
    launchCheck = layout == nil ? nil : planner.beginDataFolderCheck()
    if let startProblem { Self.log.error("\(startProblem, privacy: .public)") }
    settings.onChange(of: Set(SettingKey.automation)) { [weak self] _ in
      guard let self else { return }
      planner.update(settings: self.settings.automation)
    }
  }

  /// Why new launches get no automation; nil when they do.
  var offReason: String? { planner.currentOffReason }

  /// A plain status line (the orchestration seam's).
  var statusText: String { offReason ?? "Automation on" }

  /// At launch: warm the CLI checks, check the data folder against the recent projects, and read the
  /// opt-outs — the last two off the main thread.
  func start() {
    planner.warmChecks()
    planner.warmLaunchLookups(launchDirectories: projectRoots.map(\.path))
    if let launchCheck { checkDataFolder(launchCheck, projectRoots: projectRoots) }
    readRotationOptOuts()
    signals.start()
    // The hub lives as long as the board it owns, so this observer needs no removal.
    _ = board.addDepartureObserver { [weak self] pane in self?.turnOrigins.forget(pane: pane) }
  }

  /// At quit, after the services (`AgentAutomationController.stop`). Bounded: nothing here waits on an
  /// agent. I1b stops its signals here.
  func stop() {
    signals.stop()
  }

  /// A project was opened: Corc's data must never land inside it (§3.7). New launches get no
  /// automation until the check passes, and none for the rest of the run when the data folder is inside.
  func projectOpened(_ folder: URL) {
    guard layout != nil else { return }
    planner.warmLaunchLookups(launchDirectories: [folder.path])
    checkDataFolder(planner.beginDataFolderCheck(), projectRoots: [folder])
  }

  /// Runs `AutomationDataFolder.problem` on a thread of its own, never main: its `realpath` and `stat`
  /// block on a stale network mount (MED-1, as `AppModel.startMissingCheck`).
  private func checkDataFolder(_ check: AutomationStartGate.Check, projectRoots: [URL]) {
    guard let layout else { return }
    let planner = planner
    let helperPath = planner.helperPath
    Task {
      let problem = await OwnThread.run {
        AutomationDataFolder.problem(layout: layout, projectRoots: projectRoots, helperPath: helperPath)
      }
      planner.finishDataFolderCheck(check, problem: problem)
      if let problem { Self.log.error("\(problem, privacy: .public)") }
    }
  }

  /// The saved sessions' "Don't Rotate This Session", read off the main thread. Until then — and for the
  /// run when the file can't be read — every agent counts as opted out (LOW-5).
  private func readRotationOptOuts() {
    guard let launcher else { return }
    let planner = planner
    Task {
      let optOuts = await OwnThread.run { RotationOptOuts.reading { try launcher.previousDescriptors() } }
      planner.load(optOuts)
      if let unreadable = optOuts.unreadable { Self.log.error("\(unreadable, privacy: .public)") }
    }
  }

  /// The agent pane `pane` runs, while it is tracked.
  func agent(ofPane pane: UUID) -> AgentRef? {
    launcher?.agent(of: pane)
  }

  /// What automation may do for `agent` now (MED-6): reads and writes, reads only (its CLI version may
  /// not be written to, or its lineage can't be used), or nothing. F2–F5 ask before any write.
  func automationUse(of agent: AgentRef) -> AgentAutomationUse {
    planner.automationUse(of: agent, hasConversation: signals.hasConversation(of: agent))
  }

  /// What automation may do for `agent` now, its pane's live write pause included (lane-anyver review F1): the one
  /// answer of the routes that end or move its session — automatic rotation, Rotate Now, Start Fresh Session, Rotate
  /// To, Hand Off Now, the automatic usage move — and of the pane menu, so they agree. A change its self-check found
  /// refuses them all, in the pause's words (Chase's "Stop until fixed"); Relaunch stays the manual route. Messages and
  /// the injector read `automationUse(of:)`, and the verdict holds the pane for them.
  func liveAutomationUse(of agent: AgentRef) -> AgentAutomationUse {
    planner.automationUse(of: agent, livePause: signals.livePause(of: agent), hasConversation: signals.hasConversation(of: agent))
  }

  /// The pane's launch left its writes out, and the version its own generation reports (I1b's signals: its status line
  /// or rollout) takes them now: only a Relaunch uses it (lane-f6). Only a report of the pane's own CLI counts.
  func needsRelaunch(pane: UUID) -> Bool {
    guard let agent = agent(ofPane: pane) else { return false }
    let reported = launcher?.subscription(of: pane).flatMap { signals.reportedVersion(pane: pane, provider: $0.provider) }
    return planner.needsRelaunch(of: agent, reported: reported)
  }

  /// Whether `agent` is opted out of rotation; every agent is while the saved sessions are unread or
  /// unreadable (LOW-5).
  func isRotationOptedOut(_ agent: AgentID) -> Bool {
    planner.isRotationOptedOut(agent)
  }

  /// "Don't Rotate This Session" for `agent`: saved with its entries first. Only a save that worked
  /// changes what Corc shows and does (LOW-5).
  func setRotationOptOut(_ optOut: Bool, agent: AgentID) {
    guard let launcher else { return }
    do {
      try launcher.setRotationOptOut(optOut, agent: agent)
      planner.rotationOptOutSaved(optOut, agent: agent)
    } catch {
      Self.log.error("couldn't save Don't Rotate This Session: \(String(describing: error), privacy: .public)")
    }
  }

  /// History's resumed agent starts with "Don't Rotate This Session" on (review-hres S5). Unlike the
  /// menu's, it holds for this run even when its save fails (review-hres L13): a file that can't be saved
  /// never lets an automatic rotation hand the resumed conversation off again. False when the save failed.
  func startOptedOut(_ agent: AgentID) -> Bool {
    planner.holdRotationOptOut(agent: agent)
    guard let launcher else { return false }
    do {
      try launcher.setRotationOptOut(true, agent: agent)
      return true
    } catch {
      Self.log.error("couldn't save a resumed session's Don't Rotate This Session: \(String(describing: error), privacy: .public)")
      return false
    }
  }
}
