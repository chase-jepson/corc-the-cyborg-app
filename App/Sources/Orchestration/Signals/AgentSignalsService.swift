import AgentSignalsCore
import AgentStateCore
import Foundation
import OrchestrationCore
import OSLog
import SessionAllocation
import SessionPaneCore
import SettingsCore

/// What one agent pane's cell and the services read at a glance (core-three I1b #1).
struct AgentPaneSnapshot: Equatable, Sendable {
  let agent: AgentRef
  let provider: Provider
  let state: AgentInputState
  let reading: ContextReading
  /// The "Automation paused" banner's words and button; nil when this generation's writes are allowed.
  let pausedNotice: PausedVersionNotice?
  let isBreakerOpen: Bool
  let isRotationHold: Bool
  let isInputLocked: Bool
}

/// Every live agent pane's signals (core-three I1b #1, #4, #5). Glue only: the monitors, their spool
/// rolls, holds and early input are AgentSignalsCore's `AgentPaneMonitors`; the verdict and the banner
/// words are AgentSignalsCore's too. This service watches each agent pane automation watches — the
/// launcher's `automationPanes`, a hidden successor included from its staging on — drains them on a timer
/// off the main thread,
/// publishes a snapshot per pane, hands what it found to the services, feeds the keystroke tap to the
/// monitors, keeps the rotation hold and the input lock, and keeps each pane's "Automation paused"
/// banner on the board.
@MainActor
final class AgentSignalsService {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")
  /// How often every watched pane is drained.
  static let pollInterval: TimeInterval = 0.25

  /// Each watched pane's snapshot, by pane id, observed by pane: a cell that reads its own pane's redraws
  /// when that one changes, never when another pane's does (review-f1 B8).
  let snapshots = KeyedObservable<UUID, AgentPaneSnapshot>()

  /// The monitors, their shared spools, every pane's holds and the input typed before a pane's monitor
  /// existed. Thread-safe: the signals queue polls them, the injector drains them, the tap records.
  let monitors = AgentPaneMonitors()
  private unowned let hub: AgentAutomationHub
  /// Each watched pane's agent generation and session pane.
  private var agents: [UUID: AgentRef] = [:]
  private var sessions: [UUID: SessionPane] = [:]
  /// Which panes stop being watched, and when each one's input lock and board entries go (I7, B3).
  private var departures = PaneDepartures()
  private var observers: [UUID: @MainActor (UUID, AgentRef, [PaneSignalEvent], AgentPaneMonitor?) -> Void] = [:]
  private var timer: Timer?
  private var isPolling = false
  /// The words each Codex pane's banner offers a Relaunch in now, so a toggle change or a first conversation re-checks it (#87 gap 3).
  private var relaunchOffers: [UUID: String] = [:]
  private let queue = DispatchQueue(label: "CommandOS.agent-signals", qos: .utility)
  private let rollouts = CodexRolloutFinder(
    codexHomes: AgentToolchainConfiguration.current.codexHomeByWorkspace,
    layerSkip: AgentToolchainConfiguration.current.codexLayerSkip)

  init(hub: AgentAutomationHub) {
    self.hub = hub
  }

  // MARK: Lifecycle

  func start() {
    TerminalViewStore.shared.inputObserver = self
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  // MARK: Panes

  /// The pane's monitor, for the injector.
  func monitor(of pane: UUID) -> AgentPaneMonitor? {
    monitors.monitor(of: pane)
  }

  /// The watched pane's agent generation and its session pane, for the injector.
  func agent(of pane: UUID) -> AgentRef? { agents[pane] }
  func session(of pane: UUID) -> SessionPane? { sessions[pane] }

  /// The pane running `agent`'s generation, if it is watched.
  func pane(of agent: AgentRef) -> UUID? {
    agents.first { $0.value == agent }?.key
  }

  /// May Corc make a write of `kind` into `pane` now, as of its last drain? The injector asks
  /// again, on a fresh drain, right before it writes.
  func verdict(pane: UUID, kind: WriteKind, arbiter: ArbiterGrant = .granted, now: Date = Date(), limitContinue: LimitContinueClearance? = nil) -> InjectionVerdict? {
    guard let monitor = monitors.monitor(of: pane) else { return nil }
    // The look before the machine is read, as in `unsentInput(pane:)`: a key typed after it is stamped after it.
    let look = claudeBox(pane: pane, provider: monitor.configuration.subscription.provider, monitor: monitor)
    let codexLookedAt = monitor.now()
    let current = monitor.current
    let thread = current.signals.codexThread
    let codexScreen =
      current.signals.provider == .codex
      ? monitor.readingCodexScreen(CodexScreenReader.read(screen(of: pane), thread: thread)) : nil
    // Which conversation a Claude pane shows (cl5a): a teammate's view holds every write, as the injector's own drain
    // reads it too (`MonitorInjectionPane`). A pane with no view reads as its main conversation.
    let claudeView = current.signals.provider == .claude ? ClaudeViewReader.read(screen(of: pane), of: current.signals) : nil
    // Its lead region (cl5b): rule 4's region rule, as the injector's own drain reads it too.
    let leadRegion = current.signals.provider == .claude ? ClaudeLeadRegion.reading(on: screen(of: pane), of: current.signals) : nil
    // A limit's own "continue" (CX5): its clearance counts only with the switch on now.
    let clearance = signalSupport.isCodexLimitContinueEnabled ? limitContinue : nil
    let context = VerdictContext(
      writeGate: current.signals.writeGate(signalSupport), terminal: current.signals.terminal,
      isRotationHold: current.isRotationHold, isInputLocked: current.isInputLocked, arbiter: arbiter,
      claudeBox: current.signals.provider == .codex
        ? ClaudeBoxLook(codexOn: screen(of: pane), thread: thread, at: codexLookedAt) : look,
      claudeView: claudeView,
      leadRegion: leadRegion,
      codexScreen: codexScreen,
      limitContinue: clearance,
      codexLimitScreen: clearance == nil ? nil : CodexLimitShapes.read(screen(of: pane)),
      isPlanModeWait: current.isPlanModeWait)
    if current.signals.provider == .codex, let box = context.claudeBox { monitor.noteBoxLook(box) }
    return current.signals.machine.injectionVerdict(for: kind, now: now, context: context)
  }

  /// A Claude pane's input box as its screen shows it now (lane-rsafe): the look's time is taken on the pane's
  /// own clock before the screen is read. Nil for a Codex pane.
  private func claudeBox(pane: UUID, provider: Provider, monitor: AgentPaneMonitor) -> ClaudeBoxLook? {
    guard provider == .claude else { return nil }
    let lookedAt = monitor.now()
    return ClaudeBoxLook(on: screen(of: pane), at: lookedAt)
  }

  /// What `pane`'s terminal shows now, for the Codex screen check (CT-122); nil when it has no view.
  func screen(of pane: UUID) -> PaneScreen? {
    TerminalViewStore.shared.screen(of: pane)
  }

  /// Each drain's findings, by pane and its currently watched agent generation, for the services
  /// (F2: recorded prompts; F3: turns and readings; F4: limit signals). Returns a token for `removeObserver`.
  @discardableResult
  func addObserver(_ observer: @escaping @MainActor (UUID, AgentRef, [PaneSignalEvent]) -> Void) -> UUID {
    addObserverWithMonitor { pane, agent, events, _ in observer(pane, agent, events) }
  }

  /// The limit recorder also needs the monitor that produced a poll. Other observers keep the
  /// installed three-argument delivery and its order.
  @discardableResult
  func addObserverWithMonitor(_ observer: @escaping @MainActor (UUID, AgentRef, [PaneSignalEvent], AgentPaneMonitor?) -> Void) -> UUID {
    let token = UUID()
    observers[token] = observer
    return token
  }

  func removeObserver(_ token: UUID) {
    observers[token] = nil
  }

  // MARK: Holds (rotation, I7)

  /// The owner's Rotate Anyway passed a Codex sub-agent Corc can't tell has ended, for this rotation's handoff request (CX8). The rotation hold's end takes it back.
  func passSubAgentDoubt(pane: UUID) {
    monitors.holds.passSubAgentDoubt(pane: pane)
  }

  /// The rotation hold: no automation write but the handoff request reaches the pane (§3.8). Kept by
  /// pane id, so it holds before the pane is watched and across a monitor made again (B2).
  func setRotationHold(_ isHeld: Bool, pane: UUID) {
    monitors.holds.setRotationHold(isHeld, pane: pane)
    publishSnapshot(of: pane)
  }

  /// The fresh session that lost Plan mode waits for the owner (CX8): Corc's typed messages hold there. Messaging's own tick asks each verdict again, so nothing needs a publish.
  func setPlanModeWait(_ isWaiting: Bool, pane: UUID) {
    monitors.holds.setPlanModeWait(isWaiting, pane: pane)
  }

  /// The input lock for `paused` (I7): the pane's view drops the user's keys, pastes, Enters and mouse;
  /// the pane says why on the board; no automation write goes in either.
  func setInputLock(_ isLocked: Bool, pane: UUID) {
    TerminalViewStore.shared.setInputLocked(isLocked, pane: pane)
    monitors.holds.setInputLock(isLocked, pane: pane)
    if isLocked {
      hub.board.publish(Self.inputLockBanner, pane: pane)
    } else {
      hub.board.clear(.inputLock, pane: pane)
    }
    publishSnapshot(of: pane)
  }

  /// What the user left in `pane` that its CLI never took (CT-76) — typed text, or an Enter whose prompt
  /// never showed (lane-cx3 S3): a rotation asks right after the input lock, before it retires the pane. A
  /// pane no longer watched has none this service can see.
  func unsentInput(pane: UUID) -> UnsentInput? {
    guard let monitor = monitors.monitor(of: pane) else { return nil }
    // The look before the machine is read: a key typed after it is in the machine, stamped after the look.
    let provider = monitor.configuration.subscription.provider
    let look = provider == .codex ? codexBox(pane: pane, monitor: monitor) : claudeBox(pane: pane, provider: provider, monitor: monitor)
    if provider == .codex, let look { monitor.noteBoxLook(look) }
    let signals = monitor.current.signals
    return signals.machine.unsentInput(now: Date(), seen: look, terminal: signals.terminal)
  }

  /// `pane` runs a Codex session, and Type into Codex sessions is off now (CX8d).
  func isCodexTypingOff(pane: UUID) -> Bool {
    (monitors.monitor(of: pane)?.isCodex ?? false) && !signalSupport.isCodexWriteEnabled
  }

  /// `pane`'s Codex status row says Plan mode now (CX8h). A screen it can't read says no.
  func isCodexPlanModeShown(pane: UUID) -> Bool {
    guard let monitor = monitors.monitor(of: pane), monitor.isCodex else { return false }
    return CodexScreenReader.showsPlanMode(screen(of: pane), threadName: monitor.current.signals.codexThread.threadName)
  }

  /// `pane`'s Codex input box shows empty now, on a positive read (#89: `list_sessions`' words). A look only: it changes nothing.
  func isCodexIdleBoxShown(pane: UUID) -> Bool {
    guard let monitor = monitors.monitor(of: pane), monitor.isCodex else { return false }
    return codexBox(pane: pane, monitor: monitor).box == .empty
  }

  /// Positive screen evidence for a header's Waiting word: an approval covers the box, or the
  /// monitor says the turn ended and Codex's idle main box is visible. Neither changes write verdicts.
  func isCodexVisiblyAwaitingInput(pane: UUID, state: AgentInputState) -> Bool {
    guard let monitor = monitors.monitor(of: pane), monitor.isCodex else { return false }
    let signals = monitor.current.signals
    return CodexHeaderWait.isWaiting(
      on: screen(of: pane), thread: signals.codexThread, state: state,
      turnSettle: signals.machine.turnSettle(now: monitor.now()))
  }

  /// A look at `pane`'s input box now reads across a change of its terminal's size (CX8d). A pane with no view has no size to change.
  func isLookAcrossResize(pane: UUID) -> Bool {
    screen(of: pane)?.view?.isAcrossResize ?? false
  }

  /// A Codex pane's input box as its screen shows it now: empty only on a positive read of its idle main box. The look's time is taken before the screen is read.
  private func codexBox(pane: UUID, monitor: AgentPaneMonitor) -> ClaudeBoxLook {
    let lookedAt = monitor.now()
    let thread = monitor.current.signals.codexThread
    return ClaudeBoxLook(codexOn: screen(of: pane), thread: thread, at: lookedAt)
  }

  /// The rollout a Codex pane of `agent` follows now, its CLI's process, and every rollout that CLI held open
  /// since `since` (`CodexRolloutFinder.seenOpen`: or why it can't say), for the message search before Retry
  /// types again (review-cxw L6, review-cx6); nil for a Claude pane, or a generation no watched pane runs.
  func codexRollout(of agent: AgentRef, seenSince since: Date) -> (path: String, root: pid_t, seenOpen: CodexRolloutFinder.SeenOpen)? {
    guard let pane = pane(of: agent), let signals = monitor(of: pane)?.current.signals, signals.provider == .codex,
      let path = signals.cliFilePath, let root = session(of: pane)?.session.childPID, root > 0
    else { return nil }
    return (path, root, rollouts.seenOpen(pane: pane, since: since))
  }

  /// lane-mark15 L1c: the rotation's own lock banner, so the plain one it puts back after the switch's wait is this very banner.
  static let inputLockBanner = RotationBanners.inputLock

  /// Corc may type into this pane now: Type into Codex sessions is on, and its launch has its writes. Only then do its sub-agents' files need reading, and only then can Deliver Now pass (#86).
  func mayTypeIntoCodex(pane: UUID) -> Bool {
    guard signalSupport.isCodexWriteEnabled, let agent = agents[pane] else { return false }
    return hub.automationUse(of: agent).reason == nil
  }

  // MARK: Version gate (I1b #5)

  /// The write gate now (A17): every version Corc can read, Codex only with its writes on. Re-read at every drain.
  var signalSupport: SignalSupport {
    hub.planner.currentSettings.signalSupport
  }

  /// The live write pause of the pane running `agent` (lane-anyver review F1): its generation's own gate as the
  /// verdict reads it — a change its self-check found, a version Corc can't read; nil when no watched pane runs
  /// it or its writes run.
  func livePause(of agent: AgentRef) -> WritePause? {
    guard let pane = pane(of: agent),
      case .paused(let pause) = monitors.monitor(of: pane)?.current.signals.writeGate(signalSupport)
    else { return nil }
    return pause
  }

  /// Corc knows the pane has a conversation for a Relaunch to find (`CodexThreadWatch.hasConversation`). False for a pane it can't read: the words are true either way.
  private func hasConversation(pane: UUID) -> Bool {
    monitors.monitor(of: pane)?.current.signals.codexThread.hasConversation ?? false
  }

  /// The same, for the pane that runs `agent`.
  func hasConversation(of agent: AgentRef) -> Bool {
    pane(of: agent).map(hasConversation(pane:)) ?? false
  }

  /// The pane's "Automation paused" notice, from its own generation's version and self-check.
  func pausedNotice(pane: UUID) -> PausedVersionNotice? {
    snapshots[pane]?.pausedNotice
  }

  /// The exact CLI version the pane's own generation reported (its status line, or its rollout's
  /// `session_meta`): nil before it reported one, and nil unless the pane runs `provider` — a report never speaks for
  /// another CLI (review-i1a's nit).
  func reportedVersion(pane: UUID, provider: Provider) -> ReportedCLIVersion? {
    guard let signals = monitors.monitor(of: pane)?.current.signals, signals.provider == provider,
      let version = CLIVersion.normalized(signals.reportedVersion)
    else { return nil }
    return ReportedCLIVersion(provider: provider, version: version)
  }

  /// The pause, or that a Relaunch uses the version (lane-f6): `PausedVersionBanner`'s words — after the launch's own
  /// note when the user's Claude settings turned its hooks off (V1h delta 4).
  private func updatePausedBanner(_ notice: PausedVersionNotice?, pane: UUID) {
    let hooksOff = agents[pane].flatMap { hub.planner.hooksOffNote($0) }
    let provider = monitors.monitor(of: pane)?.configuration.subscription.provider ?? .claude
    guard let banner = PausedVersionBanner.banner(notice: notice, needsRelaunch: hub.needsRelaunch(pane: pane), hooksOff: hooksOff, provider: provider, hasConversation: hasConversation(pane: pane)) else {
      return hub.board.clear(.pausedVersion, pane: pane)
    }
    hub.board.publish(banner, pane: pane)
  }

  // MARK: The drain

  private func tick() {
    discoverPanes()
    guard !isPolling, !agents.isEmpty else { return }
    isPolling = true
    lookAtCodexOverlays()
    let (monitors, rollouts) = (monitors, rollouts)
    let childPIDs = sessions.mapValues { $0.session.childPID }
    let processChecks: [UUID: @Sendable () -> Bool] = agents.reduce(into: [:]) { checks, entry in
      let (pane, agent) = entry
      guard let pid = childPIDs[pane] else { return }
      checks[pane] = hub.launcher?.codexRolloutLiveness(pane: pane, agent: agent, childPID: pid)
    }
    let typedInto = Set(monitors.all.filter { $0.isCodex && mayTypeIntoCodex(pane: $0.paneID) }.map(\.paneID))
    queue.async { [weak self] in
      monitors.rollSpools { Thread.sleep(forTimeInterval: SharedSpool.settleSeconds) }
      let watched = monitors.all
      for monitor in watched {
        if let pid = childPIDs[monitor.paneID], let isCurrent = processChecks[monitor.paneID] {
          rollouts.look(monitor, childPID: pid, isCurrent: isCurrent)
        }
      }
      rollouts.keep(Set(watched.map(\.paneID)))
      let results = watched.map { monitor in
        (monitor: monitor, step: monitor.poll(readsCodexSubAgents: typedInto.contains(monitor.paneID)))
      }
      monitors.dropStaleEarlyInput()
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.finishPoll(results) }
      }
    }
  }

  /// The screen watch (CX3, #58): Codex writes no record while it waits at an approval, so each Codex pane's screen is read on
  /// each tick, on the main actor where its view lives. An overlay shown or gone goes to the pane's fold; its signal comes with this
  /// tick's poll. A Claude or shell pane's screen is never read here.
  private func lookAtCodexOverlays() {
    for monitor in monitors.all where monitor.isCodex {
      let shown = screen(of: monitor.paneID)
      monitor.noteCodexLook(CodexOverlayLook(on: shown))
      // Every tick, so a box out of sight counts its time with no write waiting (`CodexBoxWatch`).
      let thread = monitor.current.signals.codexThread
      _ = monitor.readingCodexScreen(CodexScreenReader.read(shown, thread: thread))
    }
  }

  private func finishPoll(_ results: [(monitor: AgentPaneMonitor,
    step: (signals: AgentPaneSignals, events: [PaneSignalEvent]))]) {
    isPolling = false
    for (monitor, step) in results {
      let pane = monitor.paneID
      guard monitors.monitor(of: pane) != nil else { continue }
      noteOwnerWaits(in: step.events, pane: pane)
      publishSnapshot(of: pane, signals: step.signals)
      deliver(step.events, pane: pane, producedBy: monitor)
    }
  }

  /// Every pane in the launcher's `automationPanes` is watched — a hidden successor from its staging
  /// on, so its first turn (the readiness reply) is read; at adopt the same pane id runs the same agent,
  /// so its monitor and what it read are kept (I1c). A pane that left the list (closed, discarded, or a
  /// replaced predecessor) stops. A retiring one keeps its input lock until the launcher has ended it:
  /// adopt drops a predecessor from the list before the grid's release takes its view, and Chase's keys
  /// must never reach it meanwhile (review-i1b on c6c35589). Its view's lock goes at that release. A pane
  /// gone for good loses its lock, banners and badges (`PaneDepartures`).
  private func discoverPanes() {
    guard hub.layout != nil, let launcher = hub.launcher else { return }
    var live: Set<UUID> = []
    for watched in launcher.automationPanes {
      live.insert(watched.paneID)
      if agents[watched.paneID] != watched.agent {
        startWatching(watched.pane, agent: watched.agent, subscription: watched.subscription)
      }
    }
    let step = departures.look(watched: agents.keys, live: live, isRetiring: launcher.isRetiring)
    for id in step.stopped { stopWatching(id) }
    for id in step.gone { leave(id) }
  }

  private func startWatching(_ pane: SessionPane, agent: AgentRef, subscription: Subscription) {
    guard let layout = hub.layout else { return }
    let settings = hub.planner.currentSettings
    let output = SessionPaneOutput(pane: pane)
    let configuration = AgentPaneSignals.Configuration(
      agent: agent.agentID.description, generation: agent.generation.signalValue, subscription: subscription,
      spoolPath: layout.signalsFile(agent.agentID).path, launchedAt: output.launchedAt,
      launchVersion: hub.planner.launchedVersion(of: agent, provider: subscription.provider),
      expectsStatusLine: subscription.provider == .claude && settings.usesClaudeStatusLine,
      hasTeamHooks: hub.planner.launchHasTeamHooks(agent))
    monitors.watch(
      paneID: pane.id, configuration: configuration, source: output,
      rolledSpoolPath: layout.rolledSignalsFile(agent.agentID).path,
      spoolCapBytes: UInt64(AgentDataLayout.signalsCapBytes))
    agents[pane.id] = agent
    sessions[pane.id] = pane
    #if DEBUG
    PtyTaps.shared.name(pane.id, agent: agent)
    #endif
    // A launch whose hooks the user's settings turned off never drains a signal: its note shows now.
    if hub.planner.hooksOffNote(agent) != nil { updatePausedBanner(nil, pane: pane.id) }
    Self.log.debug("watching \(agent.description, privacy: .public)")
  }

  /// The pane left the list: its monitor, snapshot, paused banner and rotation hold go. Its input lock
  /// stays until it is gone for good (`leave`).
  private func stopWatching(_ id: UUID) {
    monitors.unwatch(id)
    monitors.holds.setRotationHold(false, pane: id)
    agents[id] = nil
    sessions[id] = nil
    snapshots.set(nil, for: id)
    hub.board.clear(.pausedVersion, pane: id)
  }

  /// The pane is gone for good — closed, discarded, replaced, or a predecessor the launcher has ended:
  /// its input lock goes, and every banner and badge any service left on it (review-f1 B3).
  private func leave(_ id: UUID) {
    relaunchOffers[id] = nil
    setInputLock(false, pane: id)
    setPlanModeWait(false, pane: id)
    hub.board.clearAll(pane: id)
  }

  private func publishSnapshot(of pane: UUID, signals: AgentPaneSignals? = nil) {
    guard let monitor = monitors.monitor(of: pane), let agent = agents[pane] else { return }
    let current = monitor.current
    let folded = signals ?? current.signals
    let provider = folded.provider
    let notice = PausedVersionNotice(folded.noticeGate(signalSupport, now: Date()), provider: provider)
    let snapshot = AgentPaneSnapshot(
      agent: agent, provider: provider, state: folded.machine.state, reading: folded.reading(now: Date()),
      pausedNotice: notice, isBreakerOpen: folded.machine.isBreakerOpen, isRotationHold: current.isRotationHold,
      isInputLocked: current.isInputLocked)
    // A Codex pane's Relaunch words follow the toggle and its first conversation, whatever its notice does (#87 gap 3).
    let offer = provider == .codex && hub.needsRelaunch(pane: pane)
      ? VersionRelaunch.words(for: provider, hasConversation: hasConversation(pane: pane)) : nil
    if snapshots[pane]?.pausedNotice != notice || relaunchOffers[pane] != offer {
      updatePausedBanner(notice, pane: pane)
    }
    relaunchOffers[pane] = offer
    snapshots.set(snapshot, for: pane)
  }

  /// A permission prompt or an elicitation folded in this drain: that wait alerts whoever started the
  /// turn (review-i1a MED-7). Told before anything publishes the pane (N1), on the main thread's first
  /// turn after the fold; the pane cannot read Waiting for seconds after the hook line that brings it.
  private func noteOwnerWaits(in events: [PaneSignalEvent], pane: UUID) {
    if events.contains(where: \.asksOwner) { hub.turnOrigins.waitsOnOwner(pane: pane) }
  }

  private func deliver(_ events: [PaneSignalEvent], pane: UUID, producedBy monitor: AgentPaneMonitor? = nil) {
    guard !events.isEmpty, let agent = agents[pane] else { return }
    for observer in observers.values { observer(pane, agent, events, monitor) }
  }
}

// MARK: The keystroke tap (I1b #2)

extension AgentSignalsService: PaneInputObserving {
  /// The user's own key, paste or Enter in pane `id`, before it reaches the PTY: to the pane's monitor,
  /// or kept for the monitor its launch makes in a moment (B5). Focus, mouse and query answers never
  /// come here as input.
  func pane(_ id: UUID, willReceive input: PaneInputKind) {
    guard input.isUserInput else { return }
    // CX3 (#58): a Codex pane's screen as this key goes in, on this same main-thread turn. Only a look that reads an approval overlay makes
    // it a dialog key; a key with none is draft input. A Claude or shell pane is never read.
    let codexLook = monitors.monitor(of: id)?.isCodex == true ? CodexOverlayLook(on: screen(of: id)) : nil
    guard let recorded = monitors.recordUserInput(pane: id, isSubmitKey: input == .enter, isSendNow: input == .sendNow, isChordPrefix: input == .chordPrefix, isTextEdit: input.isTextEdit, codexLook: codexLook) else { return }
    noteOwnerWaits(in: recorded.events, pane: id)
    deliver(recorded.events, pane: id, producedBy: recorded.monitor)
  }

  /// cl5b (review-cl5b L3): only a watched Claude pane's view looks at its lead region after each turn of frames.
  func keepsLeadRegion(of id: UUID) -> Bool {
    monitors.monitor(of: id)?.configuration.subscription.provider == .claude
  }
}
