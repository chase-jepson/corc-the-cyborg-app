import AgentSignalsCore
import AgentStateCore
import AppKit
import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionRotation
import SettingsCore

/// F3 — context rotation (core-three plan §3.8, §4). Glue only: the decisions are SessionRotation's
/// (`RotationCoordinator`, the trigger policy, the safe point), the readings and pane rules
/// OrchestrationCore's (`RotationObservationMaker`, `RotationPaneFold`, `RotationTurnWatch`,
/// `PaneRotationControl`, `ProtectedOperationScan`, `RotationBanners`, `RotationAvailability`).
///
/// - Launch recovery runs before any pane of an agent starts: the registry runs it on the agent's first
///   lineage read or launch record, with the control installed here at init (F3 #6, I8).
/// - One coordinator per agent, made once the agent's lineage is loaded and never loaded again while a
///   refused adopt keeps automation off (review-i1c N-C); a relaunch's new generation gets a new one
///   only while the old one is idle.
/// - Each second, every shown agent pane rotation can follow through is observed with a fresh process
///   scan, so no rotation starts on a stale one (I4); pane activity reaches the coordinator in order with
///   its observations (A9). Each pane scans on its own thread, and a folder outside any repository runs
///   no git (review-f3 B4).
/// - The owner's commands reach the coordinator when they are sent, in order, never waiting for an
///   observation (review-f3 B4).
/// - The banners and the "Rotation held" badge go on `hub.board`; rotation turns go in
///   `hub.turnOrigins` (PF11) through the injector's write-ahead.
@MainActor
final class RotationService {
  static let tickInterval: TimeInterval = 1

  let hub: AgentAutomationHub
  /// Queued messages move to the successor at cutover; unconfirmed ones go into its kickoff (I2).
  let messaging: MessagingService
  /// It reads a `Stop`'s kept reply from the data folder, on its own queue (`RotationTurnWatch`).
  let turnWatch: RotationTurnWatch
  var agents: [AgentID: RotationAgent] = [:]
  /// The registry's last word on each agent's lineage, as this service read it. Written only through
  /// `keepLineage`, the registry's cache rule (review-f3 B5).
  private(set) var lineages: [AgentID: LineageLoad] = [:]
  /// Each agent's newest saved handoff (Show Handoff), when known.
  var handoffFiles: [AgentID: URL] = [:]
  /// The pane each agent's rotation banner is on.
  var bannerPanes: [AgentID: UUID] = [:]
  var making: Set<AgentID> = []
  private var folds: [UUID: RotationPaneFold] = [:]
  /// Each pane's background processes by first sighting: one holds after two scans 2 s apart (N3).
  private var sightings: [UUID: ProtectedOperationSightings] = [:]
  /// Each watched pane's agent generation, and those whose CLI exited (their turn waits fail at once).
  private var watchedPanes = WatchedPanes()
  /// The panes whose typing went off, for the coordinator's one word of it (`typingWentOff`).
  private var typingOffWatch = TypingOffWatch()
  /// Commands sent before the agent's coordinator was made; they go to it, in order, when it is.
  private var waitingCommands: [AgentID: [OwnerCommand]] = [:]
  /// F5's automatic usage moves, each for the generation it was set for: a successor never inherits it.
  private var usagePressure: [AgentID: (agent: AgentRef, pressure: UsagePressure)] = [:]
  /// F5's identity change after a move to another account (I12): the Done banner names it.
  var identities: [AgentID: String] = [:]
  /// F5 hears every status this service applies, before the banner is drawn from it.
  var onStatusChange: ((AgentID, RotationStatus, _ previous: RotationStatus) -> Void)?
  /// Whether F5 runs the agent's rotation now (a usage move, a Rotate To another account): its batch
  /// notification names it, so this service's Done and failed notices stay quiet (review-f5 MF4).
  var isFailoverMove: ((AgentID) -> Bool)?
  /// The panes Chase can see now (the waiting alerts' answer): pending and Done notify only about a pane off
  /// screen (Q118). None set, or no answer: nothing counts as on screen.
  var panesOnScreen: (() -> PanesOnScreen?)?
  /// Which pending rotations each agent was told of (Q118).
  var pendingNotices: [AgentID: RotationPendingNotices] = [:]
  private var gitDirectories = GitDirectoryCache()
  private let scanner = PaneScanScheduler()
  private var observer: UUID?
  private var timer: Timer?

  init(hub: AgentAutomationHub, messaging: MessagingService) {
    self.hub = hub
    self.messaging = messaging
    turnWatch = RotationTurnWatch(replies: hub.layout.map(LayoutCapturedReplies.init(layout:)))
    // Before any launch: the registry's first read of each agent runs its launch recovery (F3 #6).
    hub.registry?.installRecovery(PaneRotationControl(seams: RotationPaneSeamsAdapter(hub: hub)))
    // A relaunch of a rotation's exited predecessor rolls that rotation back first (review-i1c N-E).
    hub.planner.installRelaunchRollback { [weak self] agent in await self?.rollBackForRelaunch(of: agent) }
  }

  func start() {
    guard hub.registry != nil else { return }
    observer = hub.signals.addObserver { [weak self] pane, agent, events in
      self?.signalsFound(events, pane: pane, agent: agent)
    }
    let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    rebuildSavedSessions()
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    if let observer { hub.signals.removeObserver(observer) }
    observer = nil
    for agent in agents.values { agent.stop() }
    agents = [:]
  }

  /// The registry's cache rule for this service's copy too (`LineageCache`, review-f3 B5): a load older
  /// than the kept one, or an empty one over a loaded one, never replaces it.
  func keepLineage(_ load: LineageLoad, of agent: AgentID) {
    if LineageCache.keeps(load, over: lineages[agent]) { lineages[agent] = load }
  }

  // MARK: Pane menu and banners

  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability {
    guard let agent = hub.agent(ofPane: pane), let launcher = hub.launcher else {
      return .unavailable("This pane runs no agent Corc launched.")
    }
    let rotationAction: RotationAvailability.Action
    switch action {
    case .rotateNow: rotationAction = .rotateNow
    case .rotateTo: rotationAction = .rotateTo
    case .showHandoff: rotationAction = .showHandoff
    default: return .notBuiltYet
    }
    if rotationAction != .showHandoff, case .unusable(let problem)? = lineages[agent.agentID] {
      return .unavailable(problem.description)
    }
    let facts = RotationAvailability.Facts(
      isActiveGeneration: lineages[agent.agentID]?.lineage.map { $0.activeGeneration == agent.generation },
      canLaunchSuccessor: launcher.canLaunchSuccessor, status: agents[agent.agentID]?.status,
      hasExited: hub.signals.snapshots[pane]?.state == .exited,
      hasHandoff: handoffFile(of: agent.agentID) != nil)
    let refusal = RotationAvailability.refusal(rotationAction, use: hub.liveAutomationUse(of: agent), facts: facts)
    return refusal.map { .unavailable($0) } ?? .available
  }

  func rotateNow(pane: UUID) {
    guard availability(.rotateNow, pane: pane).isAvailable, let agent = hub.agent(ofPane: pane) else { return }
    command(.rotateNow, agent: agent.agentID)
  }

  /// Rotate To… and F5's Hand Off: Chase's own move to another account or model (S3 #8), at the next
  /// safe point, with the handoff F5 picked (`FailoverHandoff`: Corc builds it when the agent can't
  /// run a turn). False when the rotation can't run now.
  @discardableResult
  func rotate(pane: UUID, to target: RotationTarget, reason: RotationReason, handoff: HandoffOrigin) -> Bool {
    guard availability(.rotateTo, pane: pane).isAvailable, let agent = hub.agent(ofPane: pane),
      let rotation = agents[agent.agentID]
    else { return false }
    rotation.send(.rotate(target, handoff, reason))
    tickSoon()
    return true
  }

  /// A banner button. Show Handoff and Show Details open their sheets in the grid (`PaneBannerClick`).
  func perform(_ action: AutomationBannerAction, pane: UUID) {
    guard let agent = hub.agent(ofPane: pane) else { return }
    switch action {
    case .rotateNow, .startFreshSession:
      guard availability(.rotateNow, pane: pane).isAvailable else { return }
      command(action == .rotateNow ? .rotateNow : .startFreshSession, agent: agent.agentID)
    case .notNow: command(.notNow, agent: agent.agentID)
    // Only what the clicked banner named (lane-mark13 item 4): the board's rotation banner is the one the cell drew and the click's ask matched (`AskAnswer`).
    case .rotateAnyway: rotateAnyway(hub.board.banners(for: pane).first { $0.source == .rotation }?.rotateAnywayClick, agent: agent.agentID)
    case .cancelRotation: command(.cancel, agent: agent.agentID)
    case .tryAgain: command(.tryAgain, agent: agent.agentID)
    default: return
    }
  }

  /// Dismiss on the pane's rotation banner: a Done banner that kept a note (`RotationBanners.dismissDone`). Its coordinator ends it, and the banner goes with the status that follows. False with no
  /// coordinator to tell.
  func dismissDone(pane: UUID) -> Bool {
    guard let agent = hub.agent(ofPane: pane), let rotation = agents[agent.agentID] else { return false }
    rotation.send(.dismissDone)
    return true
  }

  /// F5's automatic usage move for `agent`'s generation, carried by each of its observations so the loop
  /// guard applies (I16).
  func setUsagePressure(_ pressure: UsagePressure, agent: AgentRef) {
    usagePressure[agent.agentID] = (agent, pressure)
  }

  /// F5's automatic move of `agent` ended, or never began.
  func clearUsagePressure(_ agent: AgentID) {
    usagePressure[agent] = nil
  }

  /// F5 stopped its automatic move of `agent` (review-f5d S-c): a run the coordinator already began for it
  /// rolls back as cancelled. The coordinator checks the run's `reason` when the input comes up, so a run of
  /// another reason that started first goes on (L-a).
  func interruptRun(of agent: AgentID, reason: RotationReason) {
    agents[agent]?.send(.interrupt(.cancelled, ifRunning: reason))
  }

  /// A Relaunch of `agent`, whose CLI exited: its rotation, when `agent` is the predecessor, rolls back
  /// first — the staged successor ends and gives back its name number — and this returns when the run has
  /// ended (review-i1c N-E). Straight to the coordinator, not through the pipeline: the relaunch waits on it.
  func rollBackForRelaunch(of agent: AgentRef) async {
    await agents[agent.agentID]?.coordinator.rollBackForRelaunch(of: agent)
  }

  /// F5 stopped the owner's move it sent through `rotate(pane:to:…)`: that move's request is dropped while
  /// it waits, and its run rolls back before cutover. A Rotate Now or Start Fresh Session sent meanwhile
  /// goes on, and nothing is held as Cancel holds it (review-f5d round 3 LOW-2).
  func withdrawMove(of agent: AgentID, to target: RotationTarget, reason: RotationReason) {
    agents[agent]?.send(.withdraw(target, reason))
  }

  /// Sent now through the agent's pipeline, never with an observation: none waits for a scan, and none
  /// is lost to the next (review-f3 B4). A fresh observation follows soon, for a command that starts a
  /// rotation there.
  private func command(_ command: OwnerCommand, agent: AgentID) {
    guard let rotation = agents[agent] else { return waitingCommands[agent, default: []].append(command) }
    rotation.send(.command(command))
    tickSoon()
  }

  /// Rotate Anyway with what its banner named, through the agent's pipeline as a command (lane-mark13 item 4). With no coordinator yet there was no banner to click.
  private func rotateAnyway(_ clicked: RotateAnywayClick?, agent: AgentID) {
    guard let rotation = agents[agent] else { return }
    rotation.send(.rotateAnyway(clicked))
    tickSoon()
  }

  /// The commands sent before `agent`'s coordinator was made, to it now.
  func sendWaitingCommands(_ agent: AgentID) {
    guard let rotation = agents[agent] else { return }
    for command in waitingCommands.removeValue(forKey: agent) ?? [] { rotation.send(.command(command)) }
  }

  // MARK: Signals

  /// One drain's events of a watched pane (a staged successor's too): the turn watch, the work fold and
  /// the pane's activity, in that order.
  private func signalsFound(_ events: [PaneSignalEvent], pane: UUID, agent: AgentRef) {
    turnWatch.feed(events, of: agent)
    let activity = fold(pane, events: events)
    guard let rotation = agents[agent.agentID] else { return }
    for found in activity { rotation.send(.activity(found, agent)) }
  }

  /// The pane's fold, made at its first look with the input it had then, and what it found.
  private func fold(_ pane: UUID, events: [PaneSignalEvent]) -> [AgentActivity] {
    guard let monitor = hub.signals.monitor(of: pane) else { return [] }
    let signals = monitor.current.signals
    let current = folds[pane]
      ?? RotationPaneFold(provider: signals.provider, seenPromptInputAt: signals.machine.lastPromptInputAt)
    let step = current.applying(events, lastPromptInputAt: signals.machine.lastPromptInputAt)
    folds[pane] = step.fold
    return step.activity
  }

  // MARK: The tick

  func tickSoon() {
    DispatchQueue.main.async { [weak self] in self?.tick() }
  }

  private func tick() {
    guard let launcher = hub.launcher, hub.registry != nil else { return }
    let panes = launcher.automationPanes
    let live = Set(panes.map(\.paneID))
    folds = folds.filter { live.contains($0.key) }
    sightings = sightings.filter { live.contains($0.key) }
    hub.launchProcesses.keep(only: live)
    hub.childVerdicts.keep(only: live)
    let changes = watchedPanes.update(
      panes.map { pane in
        WatchedPanes.Pane(
          id: pane.paneID, agent: pane.agent, hasExited: hub.signals.snapshots[pane.paneID]?.state == .exited)
      })
    for agent in changes.gone { turnWatch.forget(agent) }
    for agent in changes.exited { turnWatch.ended(agent) }
    // Nothing is removed in the data folder before its check has passed (review-rot4 S3): each sweep asks again.
    if hub.offReason == nil { turnWatch.sweepLeftoversIfDue() }
    let liveAgents = Set(panes.map(\.agent.agentID))
    waitingCommands = waitingCommands.filter { liveAgents.contains($0.key) }
    for pane in panes {
      let activity = fold(pane.paneID, events: [])
      if let rotation = agents[pane.agent.agentID] {
        for found in activity { rotation.send(.activity(found, pane.agent)) }
      }
    }
    let shown = panes.filter { hub.agent(ofPane: $0.paneID) != nil }
    for pane in shown { prepareAgent(pane) }
    // The toggle's edge: nothing observes these panes now, so this is the only word a rotation waiting in one gets.
    let wentOff = typingOffWatch.update(off: Set(panes.map(\.paneID).filter { hub.signals.isCodexTypingOff(pane: $0) }))
    for pane in panes where wentOff.contains(pane.paneID) { agents[pane.agent.agentID]?.send(.typingWentOff) }
    // Only a pane rotation observes is scanned: never a reads-only one, or a Codex one with typing off (review-f3 B4).
    let targets = shown.compactMap { pane -> ScanTarget? in
      guard agents[pane.agent.agentID]?.activeGeneration == pane.agent.generation, canFollowThrough(pane) else {
        return nil
      }
      return ScanTarget(
        pane: pane, root: pane.pane.session.childPID, folder: launcher.rotationRecord(of: pane.paneID)?.launchDirectory,
        launchTime: hub.launchProcesses.value(of: pane.paneID), launcher: launcher)
    }
    refreshDisplays()
    gitDirectories.keep(only: Set(targets.compactMap(\.folder)))
    let now = Date()
    for target in targets {
      let known = target.folder.flatMap { gitDirectories.known($0, now: now) }
      // Each pane on its own thread, one scan at a time: a slow git delays only its own pane (B4).
      scanner.start(target.pane.paneID, scan: { Self.scan(target, known: known) }) { [weak self] scan in
        guard let self else { return }
        if let folder = scan.target.folder, let looked = scan.looked {
          self.gitDirectories.record(looked, of: folder, at: Date())
        }
        let pane = scan.target.pane.paneID
        self.noteLaunchTime(scan)
        // One read of the pane's signals tells the tree by its turns and makes the observation (lane-mark6 item 1): a turn end the observation knows, the tree's look knows too.
        guard let signals = self.hub.signals.monitor(of: pane)?.current.signals else { return }
        let turns = signals.machine.turnWindows
        // Each child placed once its records are in, for as long as it runs (lane-mark8 item 3): the same verdicts a rotation's looks read. One an orphan came under keeps its
        // verdict while that orphan runs, so the orphan's class never ages (lane-mark12 item 3).
        let verdicts = self.hub.childVerdicts.note(scan.tree, root: scan.target.root, turns: turns, at: Date(), pane: pane, orphanOrigins: scan.orphans.compactMap(\.origin))
        let seen = (self.sightings[pane] ?? ProtectedOperationSightings()).noting(scan.operations(turns: turns, verdicts: verdicts), atUptime: scan.uptime)
        self.sightings[pane] = seen.sightings
        self.observe(scan.target.pane, signals: signals, protectedOperations: seen.holding, cliHelpers: scan.helpers(turns: turns, verdicts: verdicts),
          stopPhase: scan.stopPhase(turns: turns, verdicts: verdicts))
      }
    }
  }

  private struct ScanTarget: Sendable {
    let pane: AutomationPane
    let root: pid_t
    let folder: String?
    /// The helpers the pane's CLI started at launch, as known when the scan starts (lane-proc R2b): each is one process, and what it starts holds (lane-mark4 item 3).
    let launchTime: LaunchTimeProcesses
    /// The launcher, whose tracked trees name the pane's orphans for the scan (lane-mark10 item 6).
    let launcher: AgentLauncher
  }

  private struct Scan: Sendable {
    let target: ScanTarget
    /// The CLI's tree as read: for the launch-time set, and told by the pane's turns once it lands (lane-mark6 item 1).
    let tree: [ProcessSnapshotEntry]
    /// The folder's git index lock; nil when there is none.
    let lock: ProtectedOperation?
    /// What a look at the folder's git directory found; nil when the cache answered.
    let looked: GitDirectoryCache.Found?
    /// When the process tree was read (the system uptime).
    let uptime: TimeInterval
    /// What left the CLI's tree and still runs, as read with it (lane-mark10 item 6).
    let orphans: [TrackedProcessTree.Orphan]

    /// The pane's protected operations (I4, A22): the agent's work in its CLI's tree, as `turns` and `verdicts` tell it, never what the CLI started for itself (headed-89 U6) but
    /// any `git` that runs there (lane-mark3 item 8: Corc never stops git), and its folder's git index lock. What left the tree from the agent's work keeps the work rules
    /// (lane-mark11 item 2).
    func operations(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation] {
      let processes = ProtectedOperationScan.backgroundProcesses(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)
        + ProtectedOperationScan.ownGit(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)
        + (rootEntry.map { ProtectedOperationScan.workOrphans(orphans, root: $0, turns: turns, launchTime: target.launchTime, verdicts: verdicts) } ?? [])
      return processes + (lock.map { [$0] } ?? [])
    }

    /// The CLI's own process as read with the tree.
    private var rootEntry: ProcessSnapshotEntry? { tree.first { $0.pid == target.root } }

    /// What the CLI started for itself that runs (`ProtectedOperationScan.helpersInFlight`): a safe point holds on one only after a run went back for it (lane-mark4 item 1). What
    /// left the CLI's tree from one of its own is never here: retire spares it (lane-mark12 item 2).
    func helpers(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation] {
      ProtectedOperationScan.helpersInFlight(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)
    }

    /// What the CLI started at the end of the agent's last turn that still runs (`ProtectedOperationScan.stopPhase`): a wait for a busy pane says so (lane-mark10 item 8).
    func stopPhase(turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation] {
      ProtectedOperationScan.stopPhase(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)
    }
  }

  /// The pane's CLI tree now, and its folder's git index lock. The git directory comes from the cache when it knows (`GitDirectoryCache`).
  nonisolated private static func scan(_ target: ScanTarget, known: GitDirectoryCache.Found?) -> Scan {
    let tree = ProtectedOperationScan.snapshot(root: target.root)
    let uptime = ProcessInfo.processInfo.systemUptime
    let looked = known == nil ? target.folder.map { GitDirectoryCache.look($0) } : nil
    let lock = (known ?? looked)?.directory.flatMap(ProtectedOperationScan.indexLock(in:))
    let orphans = target.launcher.orphans(ofPane: target.pane.paneID)
    return Scan(target: target, tree: tree, lock: lock, looked: looked, uptime: uptime, orphans: orphans)
  }

  /// lane-proc R2b: what the pane's CLI had before its session's first prompt is its own — its MCP and plugin
  /// servers — and no rotation waits for it (`LaunchTimeProcesses`). A tree with a process the pane's set doesn't know
  /// is noted with a drain of the pane's signals made now, AFTER that tree was read: no turn activity in it
  /// means every process in the tree came before the first prompt. A spool that wasn't read to its end says
  /// nothing, and adds nothing.
  private func noteLaunchTime(_ scan: Scan) {
    let pane = scan.target.pane.paneID
    let store = hub.launchProcesses
    guard store.value(of: pane).wantsNote(of: scan.tree, root: scan.target.root),
      let monitor = hub.signals.monitor(of: pane)
    else { return }
    Task {
      let drained = await monitor.drainForWrite()
      let hasTurnActivity = drained.undrained == nil ? drained.signals.machine.turnActivitySinceStart : nil
      store.note(scan.tree, root: scan.target.root, hasTurnActivity: hasTurnActivity, pane: pane)
    }
  }

  /// One observation of an active generation's shown pane. None for a pane whose rotation could never
  /// follow through — no replay seam, an agent with no writes, a Codex session with typing off: no handoff
  /// request is ever typed there, by Rotate Now or on its own (review-i1c N-D).
  /// `signals`: the pane's signals as the scan's look read them, so its turn ends are the ones that told the tree (lane-mark6 item 1).
  private func observe(_ pane: AutomationPane, signals: AgentPaneSignals, protectedOperations: [ProtectedOperation], cliHelpers: [ProtectedOperation], stopPhase: [ProtectedOperation]) {
    let agentID = pane.agent.agentID
    guard let rotation = agents[agentID], rotation.activeGeneration == pane.agent.generation,
      let snapshot = hub.signals.snapshots[pane.paneID], let monitor = hub.signals.monitor(of: pane.paneID),
      canFollowThrough(pane)
    else { return }
    let reading = RotationPaneReading(
      agent: pane.agent, provider: pane.subscription.provider, state: snapshot.state,
      holds: hub.signals.verdict(pane: pane.paneID, kind: .handoffRequest)?.holds, reading: snapshot.reading,
      lastCleanTurnEndAt: signals.machine.lastCleanTurnEndAt,
      isTurnOpen: signals.machine.isTurnOpen,
      dependents: signals.machine.dependents, session: signals.session,
      codexSession: signals.codexSession, isSubAgentDoubtDue: monitor.isCodexSubAgentAskDue,
      isGoalDriven: signals.isCodexGoalDriven(now: Date()),
      isEnterAwaitingCount: signals.isCodexEnterAwaitingCount,
      isPlanModeShown: hub.signals.isCodexPlanModeShown(pane: pane.paneID), isSubAgentDoubtLetGo: monitor.isCodexSubAgentDoubtLetGo)
    let work = folds[pane.paneID]?.work(now: Date()) ?? .none
    let observation = RotationObservationMaker.observation(
      reading, work: work, protectedOperations: protectedOperations, owner: nil,
      settings: trigger, isOptedOut: hub.isRotationOptedOut(agentID),
      usagePressure: usagePressure[agentID].flatMap { $0.agent == pane.agent ? $0.pressure : nil }, cliHelpers: cliHelpers, stopPhase: stopPhase)
    rotation.send(.observe(observation))
  }

  /// Whether a rotation of `pane` could reach its successor at all (`RotationAvailability.canFollowThrough`).
  func canFollowThrough(_ pane: AutomationPane) -> Bool {
    guard let launcher = hub.launcher else { return false }
    return RotationAvailability.canFollowThrough(
      canLaunchSuccessor: launcher.canLaunchSuccessor, use: hub.liveAutomationUse(of: pane.agent))
  }

  /// Settings ▸ Automation ▸ Context & rotation, read at every observation (S3 #2). A Debug build launched
  /// with `--commandos-rotation-percent <n>` rotates at n % and n + 5 % instead (V1 F3.2); Settings keeps
  /// its own values.
  var trigger: RotationTrigger {
    let settings = hub.settings.automation
    let mode: SessionRotation.RotationMode
    switch settings.rotation {
    case .automatic: mode = .automatic
    case .ask: mode = .askFirst
    case .off: mode = .off
    }
    let trigger = RotationSettingsMapping.trigger(
      mode: mode, pendingPercent: settings.rotationPendingPercent, forcePercent: settings.rotationForcePercent,
      tokenCap: settings.rotationTokenCap, noticeMinutes: settings.rotationNoticeMinutes,
      budgetTurns: settings.rotationBudgetTurns, budgetWorkingMinutes: settings.rotationBudgetWorkingMinutes)
    #if DEBUG
      if let thresholds = Self.debugThresholds { return thresholds.applied(to: trigger) }
    #endif
    return trigger
  }

  #if DEBUG
    /// The launch arguments' Debug thresholds (V1 F3.2), read once; nil without the flag.
    private static let debugThresholds = RotationThresholdOverride.parse(ProcessInfo.processInfo.arguments)
  #endif

  static func isContextFull(_ state: AgentInputState) -> Bool {
    if case .contextExhausted = state { return true }
    return false
  }
}
