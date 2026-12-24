import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import CorcAsksCore
import Foundation
import OrchestrationCore
import OSLog
import SessionAllocation
import SessionRotation
import SettingsCore

/// F4 — usage limits (core-three plan §3.10, §6). Glue only: each agent pane's watch is
/// OrchestrationCore's `LimitWatchPane` (tested there, with a fake CLI on a real PTY). This service feeds
/// it every drain of the pane's signals and a timer, gathers its facts — the pane's state, Settings ▸
/// Automation, usage when on (`hub.usage`), the failover target — and carries out its answers: the
/// pane's `.limit` banner on `hub.board` (through `LimitBannerSlot`: the slot is shared, and Do Nothing
/// clears it), the limit notifications, the arbiter's limit hit (A16), Show Pane's focus and Turn On
/// Usage. Nothing is ever typed into a Claude pane (A1, A2); a Codex pane gets
/// its one "continue" only through `PaneInjector` (`LimitContinueWrite`), with `codexWritesEnabled` and `codexLimitContinue` on.
/// A Codex pane that reports a limit also gets its screen saved (`CodexLimitRecorder`), whatever those two say: read only, off this actor.
@MainActor
final class LimitWatchService {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")
  /// How often a pane at its limit is looked at again: the stale path and a reset come by time alone.
  /// The timer runs only while some pane is at its limit (review-f4 B9).
  static let tickInterval: TimeInterval = 1
  static let tickTolerance: TimeInterval = 0.5

  let hub: AgentAutomationHub
  /// F5's failover, once it is built: Keep working's automatic handoff and its move budget. Until then a
  /// Keep working decision waits for the reset and says why.
  weak var handOffs: (any LimitHandOffs)?
  private var watches: [UUID: LimitWatchPane] = [:]
  /// This service's hold on each pane's `.limit` slot.
  private var slots: [UUID: LimitBannerSlot] = [:]
  /// Each pane's limit hit still running, which Keep working's handoff waits for.
  private let handOffOrder = LimitHandOffOrder()
  private var observer: UUID?
  private var departureObserver: UUID?
  private var timer: Timer?
  private let timeText = LimitTimeText()
  /// A limit's screen, saved for Corc to learn it (CX5, D5). Nil with no data folder.
  private var recorder: CodexLimitRecorder?
  /// Recorder identity only: a reused pane ID with a new monitor cannot inherit the old
  /// monitor's provisional file, completed keys, or pending callbacks.
  private var recordingMonitors: [UUID: AgentPaneMonitor] = [:]
  /// Stop also invalidates a pending typed-resume completion from this run.
  private var recordingEpoch = UUID()
  /// A later natural failure's selected rows wait for an older visible save's
  /// disk outcome. Each candidate keeps its own frozen screen and source.
  private struct DeferredRecording {
    let capture: CodexLimitCapture
    let recorder: CodexLimitRecorder
    let pane: UUID
    let request: LimitScreenRecordingRequest
    let isSameRecorder: @MainActor @Sendable () -> Bool
  }
  private var deferredRecordings: [DeferredRecording] = []
  /// The second look at a limit's screen: the record can be read a moment before Codex draws it.
  static let limitScreenSecondLook: Duration = .seconds(2)
  /// The waits a relaunch takes back (#86 I8), as saved in the data folder. No store without one: nothing saved or taken back.
  private var waitStore: LimitWatchWaitStore?
  private var waits = LimitWatchWaits(now: Date())
  /// False for a newer Corc's file: this one never writes over it.
  private var mayWriteWaits = false
  /// Saves run here, in order, off the main actor; `waits` stays the truth.
  private let waitWrites = DispatchQueue(label: "dev.commandos.limit-waits", qos: .utility)
  /// Each watched pane's conversation, so an owner's close of the pane drops its saved wait (corc's ruling, review LOW-2).
  private var conversations: [UUID: LimitWatchConversation] = [:]
  /// How many looks, a second apart, a relaunched pane gets to take back its wait once it starts: its monitor reads it within a tick or two.
  static let relaunchLooks = 30

  init(hub: AgentAutomationHub) {
    self.hub = hub
  }

  func start() {
    guard observer == nil else { return }
    if let layout = hub.layout {
      let codexHomes = AgentToolchainConfiguration.current.codexHomeByWorkspace.values
      recorder = CodexLimitRecorder(dataFolder: layout.dataFolder, codexHomes: codexHomes.map { URL(fileURLWithPath: $0) })
      recorder?.sweepDaily()
      loadWaits(LimitWatchWaitStore(folder: layout.dataFolder))
    }
    observer = hub.signals.addObserverWithMonitor { [weak self] pane, agent, events, producingMonitor in
      self?.update(pane, agent: agent, events: events, producingMonitor: producingMonitor)
    }
    // A pane gone for good takes its watch and slot at once, timer or not (review-f4 N2).
    departureObserver = hub.board.addDepartureObserver { [weak self] pane in self?.paneLeft(pane) }
    // A resumed pane, as the launcher starts it, looks for its conversation's wait at once (#86 I8, review LOW-6); panes already running, now.
    hub.planner.installResumeWatch { [weak self] pane in Task { @MainActor in self?.relaunchStarted(pane) } }
    adoptRelaunchedPanes()
  }

  func stop() {
    recordingEpoch = UUID()
    recordingMonitors.removeAll()
    deferredRecordings.removeAll()
    watches = watches.mapValues { $0.cancellingRecordingRequests().cancellingContinueOperation() }
    if let observer { hub.signals.removeObserver(observer) }
    observer = nil
    if let departureObserver { hub.board.removeDepartureObserver(departureObserver) }
    departureObserver = nil
    timer?.invalidate()
    timer = nil
  }

  /// Resume is the only pane-menu action routed here; it only focuses the pane.
  func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability {
    guard action == .resume else { return .notBuiltYet }
    guard let state = hub.signals.snapshots[pane]?.state else {
      return .unavailable("Corc isn't watching this session.")
    }
    return LimitWatchPane.resumeRefusal(state).map(AutomationAvailability.unavailable) ?? .available
  }

  /// Resume after a limit: focus the pane, nothing typed (A1, A2).
  func resume(pane: UUID) {
    perform(.showPane, pane: pane)
  }

  /// A limit banner's button: Show Pane and Turn On Usage. Hand Off goes to F5 (the controller).
  func perform(_ action: AutomationBannerAction, pane: UUID) {
    guard let subscription = hub.launcher?.subscription(of: pane) else { return }
    let watch = watches[pane] ?? LimitWatchPane(pane: pane, subscription: subscription)
    carryOut(watch.performing(action), pane: pane, agent: hub.agent(ofPane: pane))
  }

  /// F5: a handoff did not finish; the pane waits for the reset instead, and its banner says why.
  func handOffFailed(pane: UUID, reason: String) {
    guard let watch = watches[pane] else { return }
    watches[pane] = watch.notingHandOffFailure(reason)
    update(pane, agent: hub.agent(ofPane: pane), events: [])
  }

  /// F5 (review-f4 B10): a successor that just took its cell shows its limit state now, not at its next
  /// signal — its hits while staged were never shown (I22), and the tick covers only watches with a hit.
  func refresh(pane: UUID) {
    update(pane, agent: hub.agent(ofPane: pane), events: [])
  }

  // MARK: Updates

  /// Every pane at its limit, by time alone; panes that stopped being watched leave.
  private func tick() {
    for pane in watches.keys where hub.signals.snapshots[pane] == nil { forget(pane) }
    for (pane, watch) in watches where watch.hit != nil { update(pane, agent: hub.agent(ofPane: pane), events: []) }
    keepTimer()
  }

  /// The tick runs only while some pane is at its limit (review-f4 B9), with a tolerance.
  private func keepTimer() {
    let isNeeded = observer != nil && watches.values.contains { $0.hit != nil }
    if isNeeded, timer == nil {
      let timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
      timer.tolerance = Self.tickTolerance
      self.timer = timer
    } else if !isNeeded, let timer {
      timer.invalidate()
      self.timer = nil
    }
  }

  /// One drain of `pane`'s signals, or a tick. A hidden successor gets nothing until adopt (I22): no
  /// banner, no notification.
  private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent], producingMonitor: AgentPaneMonitor? = nil) {
    guard let launcher = hub.launcher, launcher.pane(pane) != nil,
      let record = launcher.sessions().first(where: { $0.id == pane })?.record, let snapshot = hub.signals.snapshots[pane]
    else { return }
    let monitor = hub.signals.monitor(of: pane)
    var watch = watches[pane] ?? newWatch(pane, record: record, state: snapshot.state)
    if watch.subscription != record.subscription {
      watch = newWatch(pane, record: record, state: snapshot.state)
      recordingMonitors[pane] = nil
      deferredRecordings.removeAll { $0.pane == pane }
    }
    if let monitor = hub.signals.monitor(of: pane) {
      if let previous = recordingMonitors[pane], previous !== monitor {
        watch = watch.resettingRecordingForNewMonitor()
        deferredRecordings.removeAll { $0.pane == pane }
      }
      recordingMonitors[pane] = monitor
    } else if recordingMonitors.removeValue(forKey: pane) != nil {
      watch = watch.resettingRecordingForNewMonitor()
      deferredRecordings.removeAll { $0.pane == pane }
    }
    watch = watch.rebindingExit(to: monitor?.identity, generation: monitor?.configuration.generation)
    var slot = slots[pane] ?? LimitBannerSlot()
    // Do Nothing cleared the slot (or another service's banner took it): the watch stays quiet.
    if slot.noteBoard(hub.board.state, pane: pane, at: Date()) { watch = watch.notingDismissed() }
    slots[pane] = slot
    // The pane's own turn as its state machine sees it: a limit learned from the state may be a running
    // Codex turn's own (review-cx6).
    let turnSettle = monitor?.current.signals.machine.turnSettle(now: Date())
    // The "continue" check reads the watch with this drain's events folded in, so a limit learned in this drain is asked about too (#86 I9).
    let step = watch.updating(
      with: events, facts: facts(state: snapshot.state, turnSettle: turnSettle, record: record, continueCheck: (nil, .continueLine)),
      recordingFromCurrentMonitor: producingMonitor.map { $0 === hub.signals.monitor(of: pane) } ?? true,
      recordsExitEvidence: producingMonitor.map { $0 === monitor } ?? true,
      askingContinue: { [self] folded in continueCheck(pane, watch: folded) })
    watches[pane] = step.watch
    var effects = step.effects
    let unsaved = noteWait(of: step.watch, after: watch, record: record, state: snapshot.state, isTypingPlanned: effects.typeContinue)
    // Persist the spent reset and drop its wait before typing (review LOW-4). A failed save holds the write.
    if unsaved != nil { effects.typeContinue = false }
    carryOut(effects, pane: pane, agent: agent ?? snapshot.agent, events: events)
    if let unsaved { heldContinue(pane: pane, agent: agent ?? snapshot.agent, why: unsaved) }
    keepTimer()
  }

  // MARK: Waits across a relaunch (#86 I8)

  /// A pane's first watch: a relaunched pane takes back its conversation's saved wait (only its own agent's, conversation's and
  /// account's: `LimitWatchWaits.adoptable`); any other pane starts with none.
  private func newWatch(_ pane: UUID, record: AgentSessionRecord, state: AgentInputState) -> LimitWatchPane {
    let watch = LimitWatchPane(
      pane: pane, subscription: record.subscription, generation: hub.signals.monitor(of: pane)?.configuration.generation,
      monitorID: hub.signals.monitor(of: pane)?.identity)
    guard state != .exited else { return watch }
    if let carried = waits.adoptable(for: record) {
      return watch.adopting(carried, at: Self.clock()).retainingSpentResets(waits.spentKeys(for: record))
    }
    return watch.retainingSpentResets(waits.spentKeys(for: record))
  }

  /// With a writable store, save this update's spent resets before a planned Continue and after earlier saves.
  /// Return the failure if the save should hold typing.
  private func noteWait(
    of watch: LimitWatchPane, after previous: LimitWatchPane, record: AgentSessionRecord, state: AgentInputState, isTypingPlanned: Bool
  ) -> String? {
    guard let conversation = LimitWatchConversation(record) else { return nil }
    conversations[record.id] = conversation
    guard let next = waits.noting(watch, after: previous, of: conversation, state: state, at: Date()) else { return nil }
    waits = next
    guard isTypingPlanned else {
      saveWaits()
      return nil
    }
    return saveWaitsNow()
  }

  /// The typed resume this update planned is held: its saved wait couldn't be dropped from the file. The key is spent (I14); the owner resumes.
  private func heldContinue(pane: UUID, agent: AgentRef?, why: String) {
    Self.log.error("limit resume held: the saved wait wasn't dropped: \(why, privacy: .public)")
    guard let watch = watches[pane], let operation = watch.continueOperation else { return }
    watches[pane] = watch.notingContinueOutcome(
      .notWritten(LimitWatchPane.waitNotSavedReason), for: operation, at: Date())
    update(pane, agent: agent, events: [])
  }

  /// At start: a relaunched pane already running with a saved wait whose CLI has said nothing yet takes it back now. A pane resumed later is
  /// looked at when it starts (`relaunchStarted`).
  private func adoptRelaunchedPanes() {
    if (!waits.isEmpty || !waits.spentResets.isEmpty), let launcher = hub.launcher {
      for item in launcher.sessions() where watches[item.id] == nil {
        if waits.adoptable(for: item.record) != nil {
          update(item.id, agent: hub.agent(ofPane: item.id), events: [])
        } else if !waits.spentKeys(for: item.record).isEmpty {
          // Track owner close without evaluating an otherwise untouched pane at startup.
          conversations[item.id] = LimitWatchConversation(item.record)
        }
      }
    }
    keepTimer()
  }

  private func loadWaits(_ store: LimitWatchWaitStore) {
    let loaded = store.load(now: Date())
    if let problem = loaded.problem { Self.log.notice("limit waits not read: \(problem, privacy: .public)") }
    waitStore = store
    waits = loaded.waits
    mayWriteWaits = loaded.mayOverwrite
  }

  private func saveWaits() {
    guard let waitStore, mayWriteWaits else { return }
    let (waits, log) = (self.waits, Self.log)
    waitWrites.async {
      do {
        try waitStore.save(waits)
      } catch {
        log.error("limit waits not saved: \(String(describing: error), privacy: .public)")
      }
    }
  }

  /// `saveWaits`, but on the save queue and waited for: every save queued before it lands first. Nil when saved, or with no store to save to.
  private func saveWaitsNow() -> String? {
    guard let waitStore, mayWriteWaits else { return nil }
    let waits = self.waits
    return waitWrites.sync {
      do {
        try waitStore.save(waits)
        return nil
      } catch {
        return String(describing: error)
      }
    }
  }

  /// A relaunched pane just started (the launcher, through the planner: `installResumeWatch`). A resumed Codex sends nothing before its first
  /// prompt, so no drain would ask: this looks, once a second for `relaunchLooks`, until its first watch is made — its conversation's saved wait
  /// taken back, or none (review LOW-6). A receipt-only conversation is tracked for owner close without evaluating its pane.
  private func relaunchStarted(_ pane: UUID) {
    guard !waits.isEmpty else {
      if let record = hub.launcher?.sessions().first(where: { $0.id == pane })?.record,
        !waits.spentKeys(for: record).isEmpty {
        conversations[pane] = LimitWatchConversation(record)
      }
      return
    }
    Task { @MainActor [weak self] in
      for _ in 0..<Self.relaunchLooks {
        guard let self, self.observer != nil, self.watches[pane] == nil, self.hub.launcher?.pane(pane) != nil else { return }
        self.update(pane, agent: self.hub.agent(ofPane: pane), events: [])
        guard self.watches[pane] == nil else { return }
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  /// The same clocks as the facts' (review-cx LOW-b): a taken-back wait for a limit written before the Mac's last wake re-checks first.
  private static func clock() -> ResumeClock {
    ResumeClock(wall: Date(), awake: BoundedProcess.awakeUptime(), lastWake: BoundedProcess.lastWake())
  }

  /// What the pane's screen asks Corc to type once a "continue" is due, and why the pane can't take it now, by the verdict the injector will ask again on a fresh drain; no hold when it
  /// can or none is due. The screen is read only then, and only with both switches on.
  private func continueCheck(_ pane: UUID, watch: LimitWatchPane) -> (hold: LimitContinueHold?, resume: LimitResume) {
    let settings = hub.planner.currentSettings
    let now = Date()
    // Asked a tick ahead: the watch reads its clock a moment after this.
    guard watch.subscription.provider == .codex, settings.codexWritesEnabled, settings.codexLimitContinue,
      let due = watch.schedule.pending?.continueDue, now.addingTimeInterval(Self.tickInterval) >= due
    else { return (nil, .continueLine) }
    let resume = CodexLimitShapes.read(hub.signals.screen(of: pane)).resume ?? .continueLine
    // A relaunched pane's own records never show the wait it took back: its clearance names that limit (#86 I8).
    let clearance = LimitContinueClearance(due: due, resume: resume, relaunchedLimit: watch.relaunchedLimit)
    let verdict = hub.signals.verdict(pane: pane, kind: .limitContinue, now: max(now, due), limitContinue: clearance)
    guard let verdict else { return (.pane(why: "Corc isn't watching this session."), resume) }
    return (LimitContinueHold(holds: verdict.holds), resume)
  }

  private func facts(
    state: AgentInputState, turnSettle: TurnSettle?, record: AgentSessionRecord, continueCheck: (hold: LimitContinueHold?, resume: LimitResume)
  ) -> LimitWatchFacts {
    let settings = hub.planner.currentSettings
    let isUsageOn = hub.usage?.isEnabled ?? false
    let quotas = hub.usage?.quotaFacts.mapValues(\.launchQuota) ?? [:]
    let accounts = AgentToolchainConfiguration.current.accounts.map(\.subscription)
    // The owner's key or draft at a limit holds the typed resume in this pane, and a relaunch carries it (#86 I8, review HIGH-1).
    let machine = hub.signals.monitor(of: record.id)?.current.signals.machine
    // F5's choice: only an account whose successor can start (Codex once Codex writes are on).
    let target = handOffs?.targetChoice(from: record.subscription, sessionModel: record.model)
      ?? FailoverTargetPicker().choose(
        from: record.subscription, sessionModel: record.model, accounts: accounts, quotas: quotas, isUsageOn: isUsageOn,
        models: modelMapping)
    return LimitWatchFacts(
      state: state, paneName: record.name, accounts: accounts, quota: quotas[record.subscription], isUsageOn: isUsageOn,
      policy: LimitPolicy(rawValue: settings.limitPolicy.rawValue) ?? LimitDefaults.policy,
      capabilities: ResumeCapabilities(codexWritesEnabled: settings.codexWritesEnabled, codexLimitContinue: settings.codexLimitContinue),
      target: target,
      automaticMove: handOffs?.automaticMove(for: record.agent) ?? .allowed, canHandOffAutomatically: handOffs != nil,
      clock: ResumeClock(wall: Date(), awake: BoundedProcess.awakeUptime(), lastWake: BoundedProcess.lastWake()),
      jitterUnit: Double.random(in: 0...1), timeText: timeText, turnSettle: turnSettle, continueHold: continueCheck.hold,
      continueResume: continueCheck.resume, lastOwnerInputAt: machine?.lastUserInputAt, hasUnsentDraft: machine?.hasUnsentDraft ?? false)
  }

  /// Settings ▸ Agents' default model per provider, else Corc's built-in one (S4 #5). F5 maps with it
  /// too.
  var modelMapping: FailoverModelMapping {
    let defaults = hub.settings.launchDefaults
    return FailoverModelMapping(
      claude: ProviderModelDefaults(settingsDefault: defaults.model(for: .claude), builtInDefault: SettingDefaults.claudeModel),
      codex: ProviderModelDefaults(settingsDefault: defaults.model(for: .codex), builtInDefault: SettingDefaults.codexModel))
  }

  // MARK: Answers

  private func carryOut(_ effects: LimitWatchEffects, pane: UUID, agent: AgentRef?, events: [PaneSignalEvent] = []) {
    show(effects.banner, pane: pane)
    // Owned by the `.limit` slot while its banner (as this update left it) is an ask in Corc's bubble (step 6 U2).
    let banner = hub.board.banners(for: pane).first { $0.source == .limit }
    for notice in effects.notices {
      AgentNotice.post(
        id: notice.id, title: notice.title, body: notice.body, about: .limit(notice.kind, pane: pane, banner: banner))
    }
    // A rotation before its input lock rolls back, and Keep working's handoff waits for that rollback, decided
    // in this update or a later one; a rotation past its input lock finishes, and no failover starts past
    // cutover (A16, I20, review-f4 B3, review-f5 S10).
    if effects.newLimitHit != nil, let agent, let registry = hub.registry {
      handOffOrder.limitHit(pane) { await registry.arbiter(for: agent.agentID).limitHit() }
    }
    if let target = effects.handOff {
      handOffOrder.handOff(pane) { [weak self] in
        self?.handOffs?.handOff(pane: pane, to: target)
      } failed: { [weak self] reason in
        self?.handOffFailed(pane: pane, reason: reason)
      }
    }
    if effects.typeContinue, let agent, let due = effects.continueDue, let operation = effects.continueOperation {
      let clearance = LimitContinueClearance(due: due, resume: effects.continueResume, relaunchedLimit: effects.continueRelaunchedLimit)
      typeContinue(pane: pane, agent: agent, clearance: clearance, operation: operation)
    }
    if let request = effects.recordLimitScreen { recordLimitScreen(pane: pane, request: request, events: events) }
    if let exit = effects.recordLimitExit { recordLimitExit(exit) }
    // A typed "continue" after a wake waits on a reading: the account's next poll, within its backoff (B2).
    if effects.refreshUsage, let subscription = watches[pane]?.subscription { hub.usage?.requestReading(for: subscription) }
    if effects.focusPane { LimitWatchPaneFocus.focus(pane) }
    // The owner's own click (P3-Q5): Corc never turns usage on by itself.
    if effects.turnOnUsage { hub.usage?.setEnabled(true) }
  }

  /// Publishes this service's own `.limit` banner, or clears it — never a banner it did not publish.
  private func show(_ change: LimitWatchEffects.BannerChange, pane: UUID) {
    var slot = slots[pane] ?? LimitBannerSlot()
    switch slot.applying(change) {
    case .none: break
    case .publish(let banner): hub.board.publish(banner, pane: pane)
    case .clear: hub.board.clear(.limit, pane: pane)
    }
    slots[pane] = slot
  }

  /// The one Codex "continue" after its reset (I14). The App checks the provider, the flag and the
  /// policy again; the injector checks the verdict, the version and the arbiter's lease before a byte
  /// goes in.
  private func typeContinue(pane: UUID, agent: AgentRef, clearance: LimitContinueClearance, operation: UUID) {
    let monitor = hub.signals.monitor(of: pane)
    let epoch = recordingEpoch
    func currentRefusal() -> String? {
      let settings = hub.planner.currentSettings
      return LimitWatchPane.continueSwitchRefusal(
        provider: hub.launcher?.subscription(of: pane)?.provider,
        capabilities: ResumeCapabilities(codexWritesEnabled: settings.codexWritesEnabled, codexLimitContinue: settings.codexLimitContinue),
        policy: LimitPolicy(rawValue: settings.limitPolicy.rawValue) ?? LimitDefaults.policy)
    }
    let scheduledRefusal = currentRefusal()
    func currentWatch() -> LimitWatchPane? {
      guard observer != nil, recordingEpoch == epoch, hub.signals.monitor(of: pane) === monitor,
        hub.agent(ofPane: pane) == agent, let watch = watches[pane], watch.continueOperation == operation
      else { return nil }
      return watch
    }
    Task {
      // This operation can be superseded before its task gets the main actor.
      guard currentWatch() != nil else { return }
      // A refused check is a refused write: the banner says why (#86 I4), as for the injector's own refusals.
      let outcome: AutomationWriteOutcome
      if let refusal = scheduledRefusal ?? currentRefusal() {
        outcome = .notWritten(refusal)
      } else {
        outcome = await LimitContinueWrite(hub: hub).type(into: pane, agent: agent, clearance: clearance)
      }
      switch outcome {
      case .recorded: break
      case .notWritten(let reason): Self.log.notice("limit resume not typed: \(reason, privacy: .public)")
      case .uncertain(let reason, _, _): Self.log.notice("limit resume not confirmed: \(reason, privacy: .public)")
      }
      guard let watch = currentWatch() else { return }
      watches[pane] = watch.notingContinueOutcome(outcome, for: operation, at: Date())
      update(pane, agent: agent, events: [])
    }
  }

  /// A Codex limit's screen, for Corc to learn it (CX5, D5). The first
  /// report takes two looks; a supplement uses only the immediate look of
  /// another natural report. No callback samples the pane after its context changes.
  private func recordLimitScreen(pane: UUID, request: LimitScreenRecordingRequest, events: [PaneSignalEvent]) {
    let signals = hub.signals
    guard let recorder, let account = hub.launcher?.subscription(of: pane), account.provider == .codex,
      let monitor = signals.monitor(of: pane), monitor.configuration.subscription == account,
      recordingMonitors[pane] === monitor, let snapshot = signals.snapshots[pane] else {
      finishRecording(pane: pane, request: request, savedName: nil, hasRows: false)
      return
    }
    let at = Date()
    let immediateRowsAreCurrent = LimitScreenCaptureGate.allowsImmediateRows(
      for: request, events: events, machine: monitor.current.signals.machine)
      && !monitor.hasConfirmedExit && snapshot.state != .exited
    let plan = LimitScreenCapturePlan.begin(request: request, at: at,
      screenIsCurrent: immediateRowsAreCurrent) { signals.screen(of: pane) }
    if let watch = watches[pane] { watches[pane] = watch.notingRecordingFirstLook(request) }
    let source = request.sourceEventIndex.flatMap { index -> JSONLSourceBoundary? in
      guard events.indices.contains(index), case .signal(let signal) = events[index] else { return nil }
      return signal.rolloutSource
    }
    let (rollout, version) = (source?.path, monitor.current.signals.reportedVersion)
    let rolloutByteLimit = source?.endOffset ?? 0
    let context = LimitScreenCaptureContext(monitor: monitor, serviceEpoch: recordingEpoch,
      account: account, machine: monitor.current.signals.machine, state: snapshot.state,
      rolloutPath: monitor.cliFilePath, threadFollow: monitor.current.signals.codexThread.follow)
    let currentContext: @MainActor @Sendable () -> LimitScreenCaptureContext? = { [weak self] in
      guard let self, self.observer != nil, let current = signals.monitor(of: pane),
        let snapshot = signals.snapshots[pane], let account = self.hub.launcher?.subscription(of: pane),
        current.configuration.subscription == account,
        self.recordingMonitors[pane] === current else { return nil }
      return LimitScreenCaptureContext(monitor: current, serviceEpoch: self.recordingEpoch,
        account: account, machine: current.current.signals.machine, state: snapshot.state,
        rolloutPath: current.cliFilePath, threadFollow: current.current.signals.codexThread.follow)
    }
    let isCurrent: @MainActor @Sendable () -> Bool = { currentContext() == context }
    let isSameRecorder: @MainActor @Sendable () -> Bool = {
      currentContext().map { context.sameRecorder(as: $0) } ?? false
    }
    if !plan.needsSecondLook {
      saveRecording(plan.capture(second: nil, contextIsCurrent: isSameRecorder(), cliVersion: version,
        rolloutPath: rollout, rolloutByteLimit: rolloutByteLimit, rolloutSource: source), recorder: recorder, pane: pane,
        request: request, isSameRecorder: isSameRecorder)
      return
    }
    if !immediateRowsAreCurrent {
      // This drain already moved past the failed turn. Its later screen cannot be A's,
      // so finish A's immutable lines-only evidence without waiting for that read.
      saveRecording(plan.captureLater(at: at, recorderIsCurrent: isSameRecorder(), screenIsCurrent: false,
        screen: { nil }, cliVersion: version, rolloutPath: rollout, rolloutByteLimit: rolloutByteLimit,
        rolloutSource: source, confirmedExit: monitor.hasConfirmedExit),
        recorder: recorder, pane: pane, request: request, isSameRecorder: isSameRecorder)
      return
    }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.limitScreenSecondLook)
      guard let self else { return }
      self.saveRecording(plan.captureLater(at: Date(), recorderIsCurrent: isSameRecorder(),
        screenIsCurrent: immediateRowsAreCurrent && isCurrent() && !monitor.hasConfirmedExit,
        screen: { signals.screen(of: pane) }, cliVersion: version, rolloutPath: rollout,
        rolloutByteLimit: rolloutByteLimit, rolloutSource: source,
        confirmedExit: monitor.hasConfirmedExit),
        recorder: recorder, pane: pane, request: request, isSameRecorder: isSameRecorder)
    }
  }

  private func saveRecording(_ capture: CodexLimitCapture?, recorder: CodexLimitRecorder, pane: UUID,
    request: LimitScreenRecordingRequest, isSameRecorder: @escaping @MainActor @Sendable () -> Bool) {
    guard let capture else {
      finishRecording(pane: pane, request: request, savedName: nil, hasRows: false)
      return
    }
    let selectedRows = capture.looks.contains { $0.screen?.rows.isEmpty == false }
    guard let watch = watches[pane] else { return }
    let selection = watch.notingRecordingSelection(request, hasRows: selectedRows)
    watches[pane] = selection.watch
    if selection.waitsForVisibleSave {
      deferredRecordings.append(DeferredRecording(capture: capture, recorder: recorder,
        pane: pane, request: request, isSameRecorder: isSameRecorder))
      return
    }
    let chosen = selection.maySaveRows ? capture : capture.withoutRows()
    let hasRows = chosen.looks.contains { $0.screen?.rows.isEmpty == false }
    recorder.record(chosen) { [weak self] outcome in
      Task { @MainActor [weak self] in
        guard let self else { return }
        guard isSameRecorder() else {
          self.finishRecording(pane: pane, request: request, savedName: nil, hasRows: false)
          return
        }
        let name: String?
        if case .saved(let saved) = outcome { name = saved } else { name = nil }
        self.finishRecording(pane: pane, request: request, savedName: name, hasRows: hasRows)
      }
    }
  }

  private func finishRecording(pane: UUID, request: LimitScreenRecordingRequest, savedName: String?, hasRows: Bool) {
    guard let watch = watches[pane] else { return }
    watches[pane] = watch.notingRecordingOutcome(request, savedName: savedName, hasRows: hasRows)
    let ready = deferredRecordings.filter { $0.pane == pane }
    deferredRecordings.removeAll { $0.pane == pane }
    for candidate in ready {
      guard candidate.isSameRecorder() else { continue }
      saveRecording(candidate.capture, recorder: candidate.recorder, pane: pane,
        request: candidate.request, isSameRecorder: candidate.isSameRecorder)
    }
  }

  /// N3 uses only frozen typed lines from the reaped monitor. No screen is read here.
  private func recordLimitExit(_ exit: CodexProcessExit) {
    guard let recorder, hub.launcher?.subscription(of: exit.pane) == exit.subscription,
      let monitor = hub.signals.monitor(of: exit.pane), monitor.identity == exit.monitorID,
      monitor.configuration.generation == exit.generation,
      monitor.configuration.subscription == exit.subscription,
      recordingMonitors[exit.pane] === monitor
    else { return }
    recorder.record(CodexLimitCapture(kind: .unresolvedExit, at: exit.at, cliVersion: nil,
      looks: [], rolloutPath: nil, frozenLimitLines: exit.limitLines))
  }

  /// A pane gone for good: its watch and slot go, and the tick with them when no pane is at its limit.
  private func paneLeft(_ pane: UUID) {
    forgetWaitIfClosed(pane)
    forget(pane)
    keepTimer()
  }

  /// A pane gone for good while the watch runs was closed: by the owner (a stop, corc's ruling: its saved wait goes), or by a Relaunch that
  /// replaced it, whose new pane already runs the same conversation (the wait stays: `LimitWatchWaits.closing`). A quit stops this
  /// service first, so it closes nothing here.
  private func forgetWaitIfClosed(_ pane: UUID) {
    guard let conversation = conversations.removeValue(forKey: pane),
      let next = waits.closing(conversation, live: hub.launcher?.sessions().map(\.record) ?? [], at: Date())
    else { return }
    waits = next
    saveWaits()
  }

  private func forget(_ pane: UUID) {
    watches[pane] = nil
    recordingMonitors[pane] = nil
    deferredRecordings.removeAll { $0.pane == pane }
    var slot = slots.removeValue(forKey: pane) ?? LimitBannerSlot()
    _ = slot.noteBoard(hub.board.state, pane: pane, at: Date())
    if slot.applying(.clear) == .clear { hub.board.clear(.limit, pane: pane) }
  }
}

/// What F5's failover gives the limit watch (core-three §3.10, A15): Keep working's automatic handoff and
/// its move budget. F5 sets `LimitWatchService.handOffs` when it starts.
@MainActor
protocol LimitHandOffs: AnyObject {
  /// `MoveBudget` for an automatic move of `agent` now.
  func automaticMove(for agent: AgentRef) -> MoveAllowance
  /// Keep working decided: hand `pane` to `target` with a Corc-built handoff. A handoff that does
  /// not finish calls `LimitWatchService.handOffFailed(pane:reason:)`.
  func handOff(pane: UUID, to target: FailoverTarget)
  /// The target for a session on `subscription` running `sessionModel` now: the banner's Hand Off button
  /// and Keep working's move take the same one.
  func targetChoice(from subscription: Subscription, sessionModel: String) -> FailoverTargetChoice
}
