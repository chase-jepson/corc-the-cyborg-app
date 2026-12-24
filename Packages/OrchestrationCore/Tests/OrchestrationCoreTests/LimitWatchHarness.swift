import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// One pane's limit watch driven as the App drives it: every signal goes through AgentSignalsCore's own
/// input state machine (the pane's state) and to the watch, and each answer is applied the way the
/// App's executor applies it — the banner to a one-pane board, notices to a list, a typed "continue"
/// counted. Time is a fake clock (no sleep: awake time follows wall time).
final class LimitWatchHarness {
  /// 3:05 PM in Mexico City (UTC-6), Thursday Oct 8 2026.
  static let hitAt = Date(timeIntervalSince1970: 1_791_493_500)
  /// 3:10 PM.
  static let resetAt = hitAt.addingTimeInterval(300)
  /// Mon Oct 12, 9:00 AM.
  static let weeklyResetAt = Date(timeIntervalSince1970: 1_791_817_200)
  static let text = LimitTimeText(locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "America/Mexico_City")!)
  static let codexTarget = FailoverTarget(
    subscription: .codexPersonal, name: "Codex", model: "gpt-6-sol", reason: "Codex has room: weekly 30%")
  static let claudeTarget = FailoverTarget(
    subscription: .claudePersonal, name: "Claude", model: "opus", reason: "Claude has room: 5-hour 10%, weekly 20%")

  /// The pane now: a relaunch (`relaunch`) brings a new one.
  private(set) var paneID = UUID()
  let subscription: Subscription
  private(set) var machine: AgentInputStateMachine
  private(set) var watch: LimitWatchPane
  private(set) var now: Date
  /// Wall time the Mac spent asleep: awake time does not count it.
  private(set) var sleptSeconds: TimeInterval = 0
  /// When the Mac last woke (`kern.waketime`); nil until it sleeps.
  private(set) var lastWake: Date?
  var policy = LimitPolicy.waitAndResume
  var codexWritesEnabled = false
  /// The limit continue's own switch (CX5). On here, so `codexWritesEnabled` decides for these tests; a test of the switch turns it off.
  var codexLimitContinue = true
  /// Why the pane can't take a due "continue" now (the App's verdict); nil when it can.
  var continueHold: LimitContinueHold?
  /// The App's check on the FOLDED watch (#86 I9); nil = `continueHold` as it stands.
  var continueCheck: ((LimitWatchPane) -> (hold: LimitContinueHold?, resume: LimitResume))?
  /// What the pane's screen asks Corc to type (the App's look).
  var continueResume = LimitResume.continueLine
  var isUsageOn = false
  var quota: LaunchQuota?
  var target: FailoverTarget?
  /// The accounts on this Mac, and F5's whole choice when a test needs its assessments (CT-269); nil = `target` alone.
  var accounts: [Subscription] = [.claudePersonal, .codexPersonal]
  var choice: FailoverTargetChoice?
  var canHandOffAutomatically = false
  var automaticMove = MoveAllowance.allowed
  var jitterUnit = 0.0

  /// What the board shows for the pane now.
  private(set) var banner: PaneAutomationBanner?
  /// Every banner shown, in order.
  private(set) var shownBanners: [PaneAutomationBanner] = []
  private(set) var notices: [LimitNotice] = []
  private(set) var typedContinues = 0
  /// A write may still be in flight while later pane signals advance the watch.
  private(set) var continueOperations: [UUID] = []
  /// Each typed "continue"'s due time, as its effect said.
  private(set) var continueDues: [Date?] = []
  /// What each typed write typed, as its effect said.
  private(set) var typedResumes: [LimitResume] = []
  /// The limit each typed write's clearance names for a relaunched pane (#86 I8), as its effect said.
  private(set) var relaunchedLimits: [UsageLimitHit?] = []
  /// How many times the recorder was asked for.
  var limitRecordings: Int { recordedKinds.count }
  /// What it was asked to save, in order.
  private(set) var recordedKinds: [CodexLimitCapture.Kind] = []
  private(set) var recordingRequests: [LimitScreenRecordingRequest] = []

  func completeRecording(_ request: LimitScreenRecordingRequest, savedName: String?, hasRows: Bool) {
    watch = watch.notingRecordingOutcome(request, savedName: savedName, hasRows: hasRows)
  }

  func noteFirstLook(_ request: LimitScreenRecordingRequest, hasRows: Bool) {
    watch = watch.notingRecordingFirstLook(request)
  }

  @discardableResult
  func selectRecording(_ request: LimitScreenRecordingRequest, hasRows: Bool) -> Bool {
    let selected = watch.notingRecordingSelection(request, hasRows: hasRows)
    watch = selected.watch
    return selected.maySaveRows
  }

  func replaceRecordingMonitor() {
    watch = watch.resettingRecordingForNewMonitor()
  }

  func stopRecordingService() {
    watch = watch.cancellingRecordingRequests()
  }
  private(set) var focuses = 0
  private(set) var usageRefreshes = 0
  private(set) var limitHits: [UsageLimitHit] = []
  private(set) var handOffs: [FailoverTarget] = []

  init(_ subscription: Subscription = .claudePersonal, startAt start: Date = hitAt.addingTimeInterval(-60)) {
    self.subscription = subscription
    machine = AgentInputStateMachine(subscription: subscription, generation: 1)
    watch = LimitWatchPane(pane: paneID, subscription: subscription)
    now = start
  }

  // MARK: The pane

  /// A Claude pane that started and ran one clean turn; a Codex pane whose first turn ended.
  func ranOneTurn() {
    if subscription.provider == .claude { send(.sessionStarted(.startup)) }
    send(.promptSubmitted(promptID: "p1", markers: []))
    send(.turnEnded(TurnEnd(promptID: "p1")))
  }

  /// `StopFailure` with `error: rate_limit` (no window, no reset), then — for Claude — the transcript's
  /// API-error record with the window and reset time 0.2 s later.
  func hitsTheLimit(window: UsageLimitWindow = .fiveHour, resetsAt: Date? = resetAt, at time: Date = hitAt) {
    advance(to: time)
    send(.promptSubmitted(promptID: "p2", markers: []))
    failsOnTheLimit(window: window, resetsAt: resetsAt)
  }

  /// The running turn fails on the usage limit now: the same reports as `hitsTheLimit`, with no prompt.
  func failsOnTheLimit(window: UsageLimitWindow = .fiveHour, resetsAt: Date? = resetAt) {
    let bare = UsageLimitHit(subscription: subscription, window: .unknown, resetsAt: nil, observedAt: now)
    send(.turnFailed(TurnFailure(error: subscription.provider == .claude ? "rate_limit" : "usage_limit_exceeded", kind: .usageLimit(bare))))
    guard resetsAt != nil || window != .unknown else { return }
    advance(by: 0.2)
    let full = UsageLimitHit(subscription: subscription, window: window, resetsAt: resetsAt, observedAt: now)
    send(.turnFailed(TurnFailure(error: "rate_limit", kind: .usageLimit(full))))
  }

  func notice(_ notice: ClaudeAutoResumeNotice) {
    send(.notice(.autoResume(notice)))
  }

  /// One signal, now: folded by the pane's state machine and the watch together.
  func send(_ kind: AgentSignal.Kind, ownerProven: Bool = false, at time: Date? = nil) {
    let signal = AgentSignal(generation: 1, at: time ?? now, kind: kind)
    machine = machine.applying(signal)
    var events: [PaneSignalEvent] = [.signal(signal)]
    if case .promptSubmitted(let promptID, let markers) = kind {
      events.append(
        .prompt(PanePrompt(generation: 1, at: now, markers: markers, promptID: promptID, source: .hook, isOwnerProven: ownerProven)))
    }
    if case .promptRecorded(let markers) = kind {
      events.append(
        .prompt(PanePrompt(generation: 1, at: now, markers: markers, promptID: nil, source: .rollout, isOwnerProven: ownerProven)))
    }
    update(events)
  }

  /// Several signals in one drain of the pane: the watch hears of them together.
  func sendInOneDrain(_ kinds: [AgentSignal.Kind]) {
    let signals = kinds.map { AgentSignal(generation: 1, at: now, kind: $0) }
    machine = signals.reduce(machine) { $0.applying($1) }
    update(signals.map { .signal($0) })
  }

  /// A status-line update with these rate limits, read back the way the App reads the spool.
  func statusLine(fiveHourUsed: Double, fiveHourResetsAt: Date) {
    let stdin = #"{"version":"2.1.293","context_window":{"context_window_size":200000,"used_percentage":10},"rate_limits":{"five_hour":{"used_percentage":\#(fiveHourUsed),"resets_at":\#(Int(fiveHourResetsAt.timeIntervalSince1970))}}}"#
    let line = StatusLineProjection.line(stdin: Data(stdin.utf8), agent: "agent", generation: 1, at: now)
    guard case .statusLine(let sample) = SignalSpoolReader(agent: nil, generation: 1, subscription: subscription).read(line: line)
    else { return XCTFail("not a status-line line") }
    update([.statusLine(sample)])
  }

  /// One spool line, read back the way the App reads the spool: a hook's signal, or a status-line update.
  func spool(_ line: Data) {
    switch SignalSpoolReader(agent: nil, generation: 1, subscription: subscription).read(line: line) {
    case .hook(let hook): send(hook.signal.kind, at: hook.signal.at)
    case .statusLine(let sample): update([.statusLine(sample)])
    default: XCTFail("not a hook or a status-line line")
    }
  }

  // MARK: Time

  func advance(by seconds: TimeInterval) {
    now = now.addingTimeInterval(seconds)
  }

  func advance(to date: Date) {
    now = max(now, date)
  }

  /// The Mac sleeps `seconds`: wall time moves, awake time does not.
  func sleep(for seconds: TimeInterval) {
    now = now.addingTimeInterval(seconds)
    sleptSeconds += seconds
    lastWake = now
  }

  /// One drain of a real pane (`AgentPaneSignals`) at `date`: its state machine is the pane's state now, and
  /// what it found goes to the watch, as the App's limit-watch service hands it on.
  func drained(_ step: (signals: AgentPaneSignals, events: [PaneSignalEvent]), at date: Date) {
    advance(to: date)
    machine = step.signals.machine
    update(step.events)
  }

  /// One signal the pane's state machine folds, but the watch never hears of (a pane adopted after it, say):
  /// the watch learns of it from the pane's state alone.
  func sendToThePaneOnly(_ kind: AgentSignal.Kind) {
    machine = machine.applying(AgentSignal(generation: 1, at: now, kind: kind))
  }

  /// #86 I8: the CLI exits — Corc quits, crashes or updates, the Mac restarts, or the pane's own CLI ends — and the owner
  /// relaunches the same conversation: a new pane whose state machine knows nothing from before (its monitor reads the transcript
  /// from its own launch), and a new watch that takes back `carried`, what the App saved (nil: nothing was). The board starts empty.
  func relaunch(carrying carried: LimitWatchCarriedWait?, at date: Date, spentKeys: [UsageWindowKey] = []) {
    advance(to: date)
    paneID = UUID()
    machine = AgentInputStateMachine(subscription: subscription, generation: 1)
    watch = LimitWatchPane(pane: paneID, subscription: subscription)
    if let carried { watch = watch.adopting(carried, at: clock) }
    watch = watch.retainingSpentResets(spentKeys)
    banner = nil
    update([])
  }

  /// The owner presses a key in the pane now (a draft key: Rule 5's input), and the App's next update reads it.
  func ownerTypes() {
    machine = machine.recordingUserInput(at: now, isSubmitKey: false)
    update([])
  }

  /// The pane's CLI exits: what its watch carries then is what the App saved before (an exit saves nothing new).
  func exits() {
    send(.sessionEnded(reason: nil))
  }

  /// The App's timer: an update with no events.
  func tick(at date: Date) {
    advance(to: date)
    update([])
  }

  /// Timer ticks every 10 s through `seconds`.
  func ticks(for seconds: TimeInterval) {
    let end = now.addingTimeInterval(seconds)
    while now < end { tick(at: now.addingTimeInterval(10)) }
  }

  // MARK: Buttons

  func click(_ action: AutomationBannerAction) {
    apply(watch.performing(action))
  }

  /// Do Nothing: the board clears the slot, and the App tells the watch (its slot saw the banner gone).
  func dismiss() {
    banner = nil
    watch = watch.notingDismissed()
  }

  /// F5: a handoff did not finish (`LimitWatchService.handOffFailed`).
  func handOffFailed(_ reason: String) {
    watch = watch.notingHandOffFailure(reason)
    update([])
  }

  /// What the App's injector made of the typed "continue": nil = the agent recorded it.
  func continueOutcome(failure: String?) {
    watch = watch.notingContinueOutcome(failure: failure, at: now)
    update([])
  }

  func continueOutcome(_ outcome: AutomationWriteOutcome) {
    watch = watch.notingContinueOutcome(outcome, at: now)
    update([])
  }

  func continueOutcome(_ outcome: AutomationWriteOutcome, for operation: UUID) {
    guard watch.continueOperation == operation else { return }
    watch = watch.notingContinueOutcome(outcome, for: operation, at: now)
    update([])
  }

  func stopContinueCompletions() {
    watch = watch.cancellingContinueOperation()
  }

  /// The pane's account's newest usage reading: exact, observed now.
  func usageReads(fiveHour: Double? = nil, weekly: Double, perModel: [String: Double] = [:], fiveHourResets: Date? = nil) {
    let facts = QuotaFacts(
      subscription: subscription, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly, perModelFraction: perModel,
      resets: QuotaResets(fiveHourReset: fiveHourResets, weeklyReset: Self.weeklyResetAt), freshness: .exact, observedAt: now)
    quota = LaunchQuota(facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: true)
  }

  // MARK: The App's executor

  var clock: ResumeClock {
    ResumeClock(wall: now, awake: now.timeIntervalSince1970 - sleptSeconds, lastWake: lastWake)
  }

  var facts: LimitWatchFacts {
    let choice = self.choice ?? FailoverTargetChoice(target: target, assessments: [])
    return LimitWatchFacts(
      state: machine.state, paneName: "\(subscription.provider.rawValue)·personal·opus 2",
      accounts: accounts, quota: quota, isUsageOn: isUsageOn, policy: policy,
      capabilities: ResumeCapabilities(codexWritesEnabled: codexWritesEnabled, codexLimitContinue: codexLimitContinue), target: choice,
      automaticMove: automaticMove,
      canHandOffAutomatically: canHandOffAutomatically,
      clock: clock, jitterUnit: jitterUnit,
      timeText: Self.text, turnSettle: machine.turnSettle(now: now), continueHold: continueHold, continueResume: continueResume,
      lastOwnerInputAt: machine.lastUserInputAt, hasUnsentDraft: machine.hasUnsentDraft)
  }

  private func update(_ events: [PaneSignalEvent]) {
    let step = continueCheck.map { watch.updating(with: events, facts: facts, askingContinue: $0) } ?? watch.updating(with: events, facts: facts)
    watch = step.watch
    apply(step.effects)
  }

  private func apply(_ effects: LimitWatchEffects) {
    switch effects.banner {
    case .unchanged: break
    case .clear: banner = nil
    case .show(let shown):
      if shown != banner { shownBanners.append(shown) }
      banner = shown
    }
    notices += effects.notices
    if effects.typeContinue {
      typedContinues += 1
      if let operation = effects.continueOperation { continueOperations.append(operation) }
      continueDues.append(effects.continueDue)
      typedResumes.append(effects.continueResume)
      relaunchedLimits.append(effects.continueRelaunchedLimit)
    }
    if let request = effects.recordLimitScreen {
      recordedKinds.append(request.kind)
      recordingRequests.append(request)
    }
    if effects.focusPane { focuses += 1 }
    if effects.refreshUsage { usageRefreshes += 1 }
    if let hit = effects.newLimitHit { limitHits.append(hit) }
    if let target = effects.handOff { handOffs.append(target) }
  }
}
