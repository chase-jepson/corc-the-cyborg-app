import enum AgentSignalsCore.CodexSubAgentDoubt
import AgentStateCore
import Foundation
import SessionAllocation

/// One agent's rotation coordinator (plan §3.8, S3). The App feeds it an observation on every signal
/// change; it decides with the trigger policy and the safe point, and runs one rotation at a time
/// through the live protocols, asking the agent's arbiter first (A16).
///
/// Invariants it keeps: one active generation (I1, the lineage CAS), messages move only with a won
/// cutover (I2), no start without a safe point (I4), the predecessor releases last (I5), frozen before
/// the flip (I7), recoverable retirement (I8, with `RotationRecovery`), an identity record for every
/// generation (I12), no rotation loop (I16), one arbiter (I20) and no write into a full context (I30).
public actor RotationCoordinator {
  public static let handoffDeadline: TimeInterval = 10 * 60
  public static let readinessDeadline: TimeInterval = 5 * 60
  /// Handoff requests held at the write in a row before the hold counts as a failure.
  static let heldWriteLimit = 3

  public let agent: AgentID
  let environment: RotationEnvironment
  let policy = RotationTriggerPolicy()

  var lineage: AgentLineage?
  var automationOff: String?
  var episode = RotationEpisode.none
  var guards = RotationGuards.none
  var request: RotationPlan? {
    didSet { isRequestKeptForTheBox = false }
  }
  /// `request` stands only because a rollback kept it, so the owner's erase goes on (`rollBack`). His click is hours old by then, so Rotation Off and an opt-out win over it. Anything that sets `request` now is a new word, and ends this.
  var isRequestKeptForTheBox = false
  var lastObservation: RotationObservation?
  var waiting: (phase: RotationPhase, plan: RotationPlan, wait: RotationWait, isForced: Bool)? {
    didSet { if waiting != nil { isRotatedShown = false } }
  }
  var run: RotationRun? {
    didSet { if run != nil { isRotatedShown = false } }
  }
  /// Tests only (nil in the App): runs where a won run is about to give its lease back, the window an observation can
  /// land in (review-kickoff LOW-1).
  var beforeLeaseRelease: (@Sendable () async -> Void)?
  func setBeforeLeaseRelease(_ hook: (@Sendable () async -> Void)?) { beforeLeaseRelease = hook }
  /// The last run rotated, and no rotation has been due or started since: the status still says `rotated` (its Done
  /// banner and Show Handoff). A rotation due again — waiting, held, then Cancelled or gone — or a new run ends it, so
  /// the old Done never comes back as if a new rotation had finished (K3).
  var isRotatedShown = false
  var runTask: Task<Void, Never>?
  var lastRollback: RotationRollback?
  /// The plan of the run that stopped last, for Try Again to start again (`apply`).
  var stoppedPlan: RotationPlan?
  /// An owner's key was read since the last run started: what makes "You typed" true of a stop that wasn't for typed text (CX8d).
  private var hasKeySinceRunStarted = false
  /// What the last adopt still had to say (`AdoptOutcome.adopted(warning:)`), until the next run.
  var adoptWarning: String?
  /// What the last fresh session did not keep, and why (`RotationRun.launchSettings`), until the next run.
  var launchNote: String?
  /// What the last rotation stopped at the 90 % mark, in one line for the owner (`RotationStatus.stoppedNote`), until the next run.
  var stoppedNote: String?
  /// Episodes closed on a live reading (`RotationStatus.closedEpisodes`).
  var closedEpisodes = 0
  /// A rotation was due — waiting or started — since the last close on a live reading. A nominal on a missing or
  /// stale reading keeps it: after the owner's `/compact` the meter has no number for a tick or more before it
  /// reads low, and that episode must still count as closed (review-rq delta SHOULD-1).
  var isEpisodeOpen = false
  /// The newest decision: a goal drives the session, and it compacts by itself (G3).
  var isGoalCompacting = false
  /// The fresh session that got no "Continue" and waits for the owner, until they type there. Only `setOwnerWait` moves it, and that moves Plan's hold with it.
  var ownerWait: OwnerWait?
  /// The fresh session that got no "Continue" because Plan mode couldn't carry to it (`RotationRun.leavesPlanModeBehind`). Its messages hold for as long.
  var waitingAfterPlanMode: AgentRef? { ownerWait?.isPlanMode == true ? ownerWait?.agent : nil }
  var handoffFile: URL?
  /// The successor still to get "Continue" (its handoff said STATUS: working). It has no time limit (Chase, 2026-11-05: "Send it whenever ready"). Lives here only: a restart forgets it.
  public internal(set) var pendingContinue: AgentRef?
  /// The hooks the held Continue waits on now, each since the first look that found it (lane-mark8 item 5).
  var continueHold: [ContinueHold] = []
  /// Those that held it `continueHoldWordsAfter` or more: the banner names them (`RotationStatus.continueHeldBy`).
  var continueHeldBy: [ProtectedOperation] = []
  /// How long Continue waits on the same hook of the fresh session's CLI before its banner says so (lane-mark8 item 5, review-mark round 2 R4): the run's own budget for a hook. It
  /// goes on waiting after that: Continue is never typed into the Stop phase.
  static let continueHoldWordsAfter: TimeInterval = 5 * 60

  /// One hook that holds Continue, and since when: by pid and start time (`ProtectedOperation.identity`, lane-mark9 item 5), so a pid another hook reuses starts its own time.
  struct ContinueHold: Sendable, Equatable {
    let operation: ProtectedOperation
    let since: Date
  }
  /// The looks at a fresh session's Stop phase for Continue that run now, by its pane's generation (lane-mark12 item 5, review-mark3 R5-4): at most one each. A tick that finds
  /// one in flight takes no look, and Continue holds. Each answers into its shot, read by the tick that started it or, late, by `continueLookEnded`. One in flight
  /// `processReadDeadline` or more never answers: the next tick looks again, and its late answer counts for nothing (lane-mark13 item 3).
  var continueLooks: [AgentRef: ContinueLook] = [:]

  /// One Continue look in flight: its answer, when it started on the coordinator's clock, and whether the tick that started it went on without it. Only then is its answer
  /// `continueLookEnded`'s: before, the tick reads it itself, and the two never both write.
  struct ContinueLook: Sendable {
    let shot: OneShot<[ProtectedOperation]>
    let startedAt: Date
    var isLate = false
  }
  /// How long the tick that starts a Continue look waits for its answer: a look that reads answers well within it, and that tick goes on as before. One that doesn't stays in
  /// flight off the pipeline, and the tick goes on holding Continue. Before, every tick waited up to the 5 s read deadline on a stuck read, ticks came every second, and the owner's
  /// Cancel, Rotate Anyway and Not Now queued behind them.
  static let continueLookInlineWait: TimeInterval = 0.25
  /// Handoff requests held at the write in a row (#5).
  var heldRequestWrites = 0
  /// The handoff the agent wrote for a run that then went back for the CLI's own hook (lane-mark12 item 9): the next run takes it, when nothing happened in the session since its
  /// reply, so the owner's Rotate Anyway costs no second handoff turn. Activity in that session, Cancel, Not Now, the episode's end and a won rotation drop it.
  var keptHandoff: KeptHandoff?
  /// The Stop-phase hooks the owner told Corc to end with Rotate Anyway on their hold (lane-mark12 item 9), until an end of one reports it ended (lane-mark13 item 1), or the run
  /// rotates, goes back for another reason than the CLI's own hook, or is cancelled (lane-mark13 item 6), or the episode ends: Not Now, typing off, Rotation Off, the session
  /// opted out, or no rotation due any more (lane-mark14 item 4). A look that doesn't list one keeps it.
  var hooksToEnd: [ProtectedOperation] = []
  /// The told hooks whose end runs now, by identity: a look while one runs starts no second end of it.
  var hooksEnding: Set<ProtectedOperation.Identity> = []
  /// The told hooks Corc ended for the owner's click (an end that reached a hook still running, `RotationSessionControl.endHook(_:)`), at the click or once a `git` ended
  /// (lane-mark16, headed-mark7 R4): the rotation's done note names them as it names what retire ended. They go with the owner's word (`dropTheOwnersWord`).
  var hooksEndedForTheClick: [ProtectedOperation] = []

  /// The owner's word on the hooks to end goes: the told hooks, and what was ended for them.
  func dropTheOwnersWord() {
    hooksToEnd = []
    hooksEndedForTheClick = []
  }

  /// A handoff kept for the next run: its session, the nonce its reply answered, and its text.
  struct KeptHandoff: Sendable, Equatable {
    let predecessor: AgentRef
    let nonce: String
    let handoff: CapturedHandoff
    /// Kept by the owner's Cancel at the switch's wait (lane-mark17 item 2): a look below the mark with no request is no end of its episode, so it keeps it. Activity still drops it.
    var isFromCancel = false
  }
  /// When each process the CLI started between turns was first listed by the observations in a row, by identity (lane-mark12 item 12): it holds the safe point before the request
  /// only once listed `ProtectedOperation.heldAfter` after that, as the agent's work does (the App's `ProtectedOperationSightings`). One missing from an observation starts over.
  var betweenTurnsSeen: [ProtectedOperation.Identity: Date] = [:]
  /// The start waiting for its arbiter lease, a hop off this actor: no run exists yet for a stopper to stop
  /// — Cancel, an interrupt, a Relaunch's rollback, F5's withdrawal — so each one fires its interruption,
  /// and the start checks it once the arbiter answers (review-cl1b, rot1 delta; review-flag1 SHOULD-1).
  var pendingStart: PendingStart?
  /// Every phase this coordinator passed, in order (History, tests).
  public internal(set) var phaseHistory: [RotationPhase] = []

  public init(agent: AgentID, environment: RotationEnvironment) {
    self.agent = agent
    self.environment = environment
  }

  // MARK: API

  /// Loads the lineage. Launch recovery (`RotationRecovery`) runs before this, before any pane starts.
  @discardableResult
  public func load(expectingHistory: Bool = false) async -> RotationStatus {
    switch await environment.store.load(expectingHistory: expectingHistory) {
    case .loaded(let loaded):
      lineage = loaded
      automationOff = nil
      guards = RotationGuards(automaticStarts: Self.recentSuccessorStarts(in: loaded, before: environment.clock.now()))
    case .empty:
      lineage = nil
      automationOff = "This agent has no history yet."
    case .unusable(let problem):
      lineage = nil
      automationOff = problem.description
    }
    return publish()
  }

  /// One observation of the active generation. Starts a rotation when the policy says so; returns at
  /// once (a rotation runs on its own task).
  @discardableResult
  public func observe(_ observation: RotationObservation) async -> RotationStatus {
    if lineage == nil, automationOff == nil { await load() }
    guard automationOff == nil, let active = lineage?.activeGeneration,
          observation.agent == AgentRef(agentID: agent, generation: active)
    else { return publish() }
    lastObservation = observation
    // lane-mark14 item 4 (review-mark5 R5-I): each told hook is ended only after this look's decision (the `defer`). With Rotation Off, the session opted out or the reading
    // back below every mark, no rotation is due (`.nominal`), and the owner's word ends with its episode first.
    noteBetweenTurns(observation)
    defer { endHooksToldToEnd() }
    if observation.carried.isPlanModeShown, run?.predecessor == observation.agent { run?.hasSeenPlanRow = true }
    // A wait for the owner's word speaks of the session it was on. A Relaunch that kept this coordinator has a new one: its banner would never go. Plan's wait moves with a Relaunch by itself.
    if run == nil, let wait = ownerWait, !wait.isPlanMode, wait.agent != observation.agent { await setOwnerWait(nil) }
    // What was unsent went (an at-prompt verdict holds for none of it): still Chase's own input, no longer unsent (review-f3a L4). Text: "You have text typed" is no longer true. An Enter with no
    // record: "You typed" is true only of a key read since the run started. With none, its own words stay: a person who pressed nothing else is never told they typed (CX8d).
    if let rollback = lastRollback, rollback.isUnsentInput, observation.input == .atPrompt, rollback == .unsentDraft || hasKeySinceRunStarted { lastRollback = .youTyped }
    // An observation comes only with the toggle on: what the toggle stopped is over. Nothing of it stays: the policy decides from here.
    if lastRollback?.isTypingStop == true { lastRollback = nil }
    noteFirstReading(observation)
    if let command = observation.owner { apply(command, shown: observation.protectedOperations) }
    if run != nil { return publish() }
    if pendingContinue == observation.agent, observation.input == .atPrompt { await writeContinue() }
    // lane-mark10 item 4 (headed-mark2 M7): Claude prints while its Stop hooks run ("running stop hooks…"), so the fresh session reads busy, never at its prompt, all through the
    // hook Continue waits for. Its 5 minutes run from the first look that found it all the same: a look whenever the tick's scan lists one of the CLI's own, or one already holds.
    else if pendingContinue == observation.agent, !observation.cliHelpers.isEmpty || !continueHold.isEmpty { await timeContinueHold() }
    if run != nil || pendingStart != nil { return publish() }
    // Rotation Off always wins (review-echo F2): a stuck Rotate Now at 2 %, Rotation Off set later, and the erase hours on rotated. Nothing of it stays, as at the toggle (`typingWentOff`), so the banner stops saying "the rotation goes on". A click now is a new word, and it goes.
    if isRequestKeptForTheBox, observation.settings.mode == .off || observation.isOptedOut {
      request = nil
      episode = .none
      waiting = nil
    }
    return await decide(observation)
  }

  /// Rotate To…, Hand Off (S3 #8): Chase's own move to `account` and `model`, from an agent-written or
  /// a Corc-built handoff. Starts at the next safe point. An automatic usage move comes only as
  /// the observation's `usagePressure`, so every loop-guard hold applies to it (I16).
  @discardableResult
  public func rotate(
    to account: Subscription, model: String, reason: RotationReason, handoff: HandoffOrigin
  ) async -> RotationStatus {
    // A run that is already stopping (F5's stop fired, the rollback not done) keeps the request: it starts at the
    // next observation, as after any rollback. A run that is not stopping goes on, and the request drops
    // (review-rot2 LOW-1).
    if (run != nil || pendingStart != nil) && !isStopping { return publish() }
    request = RotationPlan(
      reason: reason, origin: handoff, target: RotationTarget(account: account, model: model), initiator: .owner)
    guard run == nil, pendingStart == nil, let lastObservation else { return publish() }
    return await decide(lastObservation)
  }

  /// Whether the running rotation, or the start waiting for its lease, has been told to stop and has not ended.
  private var isStopping: Bool {
    (run?.interruption ?? pendingStart?.interruption)?.reason != nil
  }

  /// An owner command — a banner button, Rotate Now — applied when it is sent, not at the next
  /// observation (review-f3 B4): Cancel stops a running rotation at once, and commands sent one after
  /// another all apply, in order. Rotate Anyway passes the processes the last observation named: the ones
  /// its banner showed. A command never starts a rotation by itself; the next observation, with its fresh
  /// scan, does (I4).
  @discardableResult
  public func command(_ command: OwnerCommand) async -> RotationStatus {
    if lineage == nil, automationOff == nil { await load() }
    guard automationOff == nil else { return publish() }
    apply(command, shown: lastObservation?.protectedOperations ?? [])
    endHooksToldToEnd()
    return publish()
  }

  /// The owner's Rotate Anyway on the pane's banner, with what that banner showed (lane-mark13 item 4, review-mark4 F4). It passes, or ends, only what the banner named, and only
  /// while its wait still stands: a click on a banner that changed under it (the process banner turned into the hook's hold, the hook's into another's) does nothing. With no banner
  /// known (nil), nothing happens either. `command(.rotateAnyway)` acts on whatever waits now: the App never sends it.
  @discardableResult
  public func rotateAnyway(_ clicked: RotateAnywayClick?) async -> RotationStatus {
    if lineage == nil, automationOff == nil { await load() }
    guard automationOff == nil, let clicked, clicked.answers(waiting?.wait) else { return publish() }
    apply(.rotateAnyway, shown: lastObservation?.protectedOperations ?? [], clicked: clicked)
    endHooksToldToEnd()
    return publish()
  }

  /// The owner turned typing off for this pane (the App reads the toggle's edge: `TypingOffWatch`). With it off no observation comes, and no run ran into the toggle, so nothing else clears: a Rotate Now
  /// still waiting for its safe point fired hours later at any percent, past Rotation Off and the owner's own typing, and an automatic rotation in its notice started at the first look back, with no new
  /// notice (CX8e). The same rule as a stop at the toggle: nothing of it stays, and with the toggle back the policy decides from a clean episode. A run under way stops at its own check; a request clicked
  /// during it goes now.
  public func typingWentOff() {
    request = nil
    keptHandoff = nil
    dropTheOwnersWord()
    run?.hasTypingGoneOff = true
    guard run == nil, pendingStart == nil else { return }
    episode = .none
    waiting = nil
    publish()
  }

  /// Input or a turn in `agent`'s pane. In the running rotation's predecessor, after the handoff
  /// request, it rolls the rotation back (A9, I7) — the request's own turn, whose prompt holds this
  /// rotation's nonce, is the one exception. A turn Codex started on its own (a goal) rolls it back too,
  /// with its own reason: no one typed (C0b2 R5); so does one Claude started on its own (V1h V2, V1j: a
  /// finished background task, a cron or `/loop` fire, an auto-continuation), with its own. A Claude turn
  /// that looks typed, with no key in this run, stops the run at once, and its words wait up to
  /// `ownTurnRecordWait` for the record that says Claude started it (review-cl3b SHOULD-2). In a successor
  /// waiting for Continue, it drops the Continue: the pane is in use. Any other generation is ignored (a
  /// successor's kickoff turn too). A record older than the running rotation is ignored too: it was read
  /// late, and the run's safe point came after it (LOW-2).
  public func activity(_ activity: AgentActivity, of agent: AgentRef) async {
    if agent == pendingContinue { dropContinue() }
    // Anything the session did since its kept handoff makes that handoff stale (lane-mark12 item 9).
    if agent == keptHandoff?.predecessor { keptHandoff = nil }
    if Self.isOwnersKey(activity) {
      hasKeySinceRunStarted = true
      // A key read late, after the run moved the wait off this session: a rollback won't bring it back (R2).
      if agent == run?.ownerWaitMovedFrom?.agent { run?.ownerWaitMovedFrom = nil }
      if agent == ownerWait?.agent {
        await setOwnerWait(nil)
        publish()
      }
    }
    guard let current = run, agent == current.predecessor, !current.isCutoverWon else { return }
    switch activity {
    case .recorded(let found, let at):
      guard at >= current.startedAt else { return }
      await self.activity(found, of: agent)
    case .turnStartedOnItsOwn:
      current.interruption.fire(.turnStartedOnItsOwn)
    case .backgroundTaskTurnStarted:
      if let since = current.ownTurnCheckSince, environment.clock.now().timeIntervalSince(since) <= Self.ownTurnRecordWait {
        current.ownTurnVerdict.resolve(.backgroundTaskTurn)
      }
      current.interruption.fire(.backgroundTaskTurn)
    case .userInput:
      // The owner's own key: the stop is theirs, whatever record comes after it.
      current.ownTurnVerdict.resolve(.youTyped)
      current.interruption.fire(.youTyped)
    case .turnStarted(let prompt):
      if current.phase == .requestingHandoff, !current.isRequestTurnSeen, let nonce = current.handoffNonce,
         prompt?.contains(nonce) == true
      {
        run?.isRequestTurnSeen = true
        return
      }
      // A Codex prompt comes from its own record (`promptRecorded`): typed. A Claude line may be Claude's own.
      if current.predecessorProvider == .claude, current.ownTurnCheckSince == nil {
        run?.ownTurnCheckSince = environment.clock.now()
      }
      current.interruption.fire(.youTyped)
    }
  }

  /// The one way a wait for the owner starts and ends. Plan's wait and the pane's hold on Corc's typed messages move together here, so neither can outlive the other.
  func setOwnerWait(_ wait: OwnerWait?) async {
    let oldPlan = waitingAfterPlanMode
    guard ownerWait != wait else { return }
    ownerWait = wait
    let newPlan = waitingAfterPlanMode
    guard oldPlan != newPlan else { return }
    // On first, then off: no moment with no hold when the wait moves.
    if let newPlan { await environment.control.setPlanModeWait(true, of: newPlan) }
    if let oldPlan { await environment.control.setPlanModeWait(false, of: oldPlan) }
  }

  /// Whether a fresh session waits after Plan mode, for a Relaunch to ask before it replaces this coordinator.
  public var isWaitingAfterPlanMode: Bool { waitingAfterPlanMode != nil }
  /// What that wait's banner says, for the coordinator that replaces this one; nil with no such wait.
  public var planWaitNote: String? { waitingAfterPlanMode == nil ? nil : ownerWait?.note }

  /// A Relaunch resumes the waiting session's conversation in default mode, in a new pane: the wait, the hold and the banner's words go with it, and that pane's key ends them.
  /// For this coordinator, or the one that replaces it: what it asks the owner is the same.
  public func waitAfterPlanMode(in agent: AgentRef, note: String? = nil) async {
    let words = note ?? planWaitNote ?? Self.planModeNotCarried
    launchNote = words
    await setOwnerWait(OwnerWait(agent: agent, isPlanMode: true, note: words))
    publish()
  }

  /// The owner's own key, as it came or read late. A prompt record alone may be a message Corc typed.
  private static func isOwnersKey(_ activity: AgentActivity) -> Bool {
    switch activity {
    case .userInput: true
    case .recorded(let found, _): isOwnersKey(found)
    case .turnStarted, .turnStartedOnItsOwn, .backgroundTaskTurnStarted: false
    }
  }

  /// How long a Claude turn that looked typed waits for the record that says Claude started it: AgentSignalsCore's
  /// own wait for that record (`AgentPaneSignals.originWaitSeconds`; it lands about 0.1 s after the hook line).
  static let ownTurnRecordWait: TimeInterval = 1

  /// Stops a running rotation before cutover, or a start still waiting for its arbiter lease, and returns
  /// when it has ended. A Relaunch's rollback (`rollBackForRelaunch`) and `interrupt(_:ifRunning:)` call it.
  /// The arbiter's limit hit never does: it fires the closure the start gave `acquire`, which fires the same
  /// interruption and waits for the run (A16).
  public func interrupt(_ reason: RotationRollback) async {
    if let pending = pendingStart {
      pending.interruption.fire(reason)
      _ = await pending.ended.wait()
      return
    }
    guard let current = run else { return }
    current.interruption.fire(reason)
    await runTask?.value
  }

  /// Stops the running rotation before cutover only when it runs for `runReason`, and returns when it has
  /// ended. Checked here, where the run is, so a caller stopping its own move (F5) never stops a run of
  /// another reason that started first — the owner's Rotate Now, say (review-f5d L-a). For a direct caller
  /// that needs the end; one that feeds the coordinator its activity uses `interruptWithoutWaiting`.
  public func interrupt(_ reason: RotationRollback, ifRunning runReason: RotationReason) async {
    guard isRunning(runReason) else { return }
    await interrupt(reason)
  }

  /// F5 stopping its own move, as `interrupt(_:ifRunning:)` with the same reason check, but it returns once the
  /// run or the start waiting for its lease is told to stop: that ends on its own task. No one waits for that
  /// end, and the App's one ordered pipeline must not: a run stopped by a Claude turn that only looked typed
  /// waits up to `ownTurnRecordWait` for that turn's record, and the record comes through the same pipeline.
  /// Queued behind a stop that waited, it came too late, and the stop read "You typed" (review-rot2 LOW-1).
  public func interruptWithoutWaiting(_ reason: RotationRollback, ifRunning runReason: RotationReason) {
    guard isRunning(runReason) else { return }
    run?.interruption.fire(reason)
    pendingStart?.interruption.fire(reason)
  }

  /// Whether the running rotation, or the start waiting for its lease, runs for `runReason`.
  private func isRunning(_ runReason: RotationReason) -> Bool {
    (run?.plan ?? pendingStart?.plan)?.reason == runReason
  }

  /// Chase relaunches `agent`, whose CLI exited (review-i1c N-E). When it is the running rotation's
  /// predecessor, the rotation rolls back first, as cancelled: its staged successor ends and gives back the
  /// name number it held, and the agent no longer counts as running, so the relaunch is the same agent's
  /// next generation under its own number. Returns when the run has ended. Past a won cutover nothing rolls
  /// back: it returns once the run has ended, and the relaunch goes on as after any rotation.
  public func rollBackForRelaunch(of agent: AgentRef) async {
    guard (run?.predecessor ?? pendingStart?.predecessor) == agent else { return }
    await interrupt(.cancelled)
  }

  /// F5 stops the owner's move it sent with `rotate(to:…)` — Rotate To, Hand Off — to `target` for
  /// `reason`: its request is dropped while it still waits, and a run of it rolls back before cutover.
  /// Nothing else: a newer request (Rotate Now, Start Fresh Session, another move) and a run of another
  /// plan go on, and the episode is not held as Cancel holds it — Chase clicked nothing (review-f5d round
  /// 3 LOW-2). Returns at once: a run it stopped ends on its own task.
  @discardableResult
  public func withdraw(to target: RotationTarget, reason: RotationReason) -> RotationStatus {
    if request?.isOwnersMove(to: target, reason: reason) == true { request = nil }
    if let run, run.plan.isOwnersMove(to: target, reason: reason) { run.interruption.fire(.cancelled) }
    if let pendingStart, pendingStart.plan.isOwnersMove(to: target, reason: reason) {
      pendingStart.interruption.fire(.cancelled)
    }
    return publish()
  }

  /// The owner dismissed a Done banner that kept a note (`RotationStatus.isNoteKept`): the notes go, and so does the Done. A wait for the owner keeps its own words, and nothing else changes. Only the
  /// last rotation's Done: a run, or a rotation due again, has its own banner by then.
  @discardableResult
  public func dismissDone() -> RotationStatus {
    guard run == nil, pendingStart == nil, waiting == nil, isRotatedShown else { return publish() }
    stoppedNote = nil
    launchNote = Self.withoutQuietNote(launchNote)
    isRotatedShown = false
    return publish()
  }

  /// `note` without "Corc went on…" (`CodexSubAgentDoubt.wentOn`); nil when nothing else is left.
  static func withoutQuietNote(_ note: String?) -> String? {
    guard let note else { return nil }
    let kept = note.replacingOccurrences(of: CodexSubAgentDoubt.wentOn, with: "").trimmingCharacters(in: .whitespaces)
    return kept.isEmpty ? nil : kept
  }

  /// Waits for the running rotation, if any, to end.
  @discardableResult
  public func waitForRun() async -> RotationStatus {
    await runTask?.value
    return publish()
  }

  public var status: RotationStatus { makeStatus() }

  // MARK: Deciding

  /// `shown`: the protected operations of the observation the command answers. `clicked`: what Rotate Anyway's banner named (lane-mark13 item 4); nil passes what waits now.
  private func apply(_ command: OwnerCommand, shown: [ProtectedOperation], clicked: RotateAnywayClick? = nil) {
    let isClicked = { (operation: ProtectedOperation) in clicked?.names(operation) ?? true }
    switch command {
    case .tryAgain:
      // On Codex a click on a stop that something in the box caused, with that box still holding, stands as the owner's own, whatever the count says: it waits for the box, and the banner says so (CX8g, live: the banner went and nothing started). With the box free the count decides, as below. Claude's panes are as before.
      var isHeldAtTheBox = false
      if case .idleHold? = lastObservation?.input { isHeldAtTheBox = true }
      let wasStoppedAtTheBox = isHeldAtTheBox && (lastRollback?.isUnsentInput == true || lastRollback == .inputNotConfirmed) && lineage?.active?.start.account.provider == .codex
      guards = guards.clearingPause()  // the goal count too
      heldRequestWrites = 0
      lastRollback = nil
      // The click starts what stopped, or the safe point's banner says what it waits for. An automatic plan comes back only on a reading past its mark, and an Enter since the last count leaves
      // none; an owner's own plan never had one. Either way the click took the banner away and started nothing, with no word (CX8d, live 20:46:51, 20:51:05). So an owner's own plan starts at any count,
      // and an automatic one while an Enter hides the count. That Enter can be his own /compact, which no reading shows until a count lands: the run then goes anyway, on his own click, at the cost of
      // one fresh session (CX8e, F7). An automatic plan on a real count below its marks, or on a /compact already read as one (Q117), is nothing due: the click starts nothing.
      if request == nil, let stoppedPlan, stoppedPlan.initiator == .owner || lastObservation?.readingPause == .enterSinceLastCount || wasStoppedAtTheBox {
        request = RotationPlan(reason: stoppedPlan.reason, origin: stoppedPlan.origin, target: stoppedPlan.target, initiator: .owner)
      }
    case .cancel:
      run?.interruption.fire(.cancelled)
      run?.isCancelled = true
      pendingStart?.interruption.fire(.cancelled)
      request = nil
      keptHandoff = nil
      dropTheOwnersWord()
      episode = episode.applying(.cancel)
      guards = guards.endingEpisode()
      endKeptWorking()
      // With no time limit, a held Continue would start the work hours after the owner said stop.
      dropContinue()
    case .notNow:
      episode = episode.applying(command)
      keptHandoff = nil
      dropTheOwnersWord()
      // Under the goal hold, Not Now drops Chase's own request too: it would otherwise hold on (C0b2 R5). So
      // does Not Now on the sub-agents banner: he was asked, and said no.
      if guards.isHeldForGoal { request = nil }
      if case .subAgentsRunning? = waiting?.wait { request = nil }
    case .rotateAnyway:
      // Only what the banner named when Chase clicked: a process born since is in the newest scan but was
      // never shown, so it still holds and the banner asks again (review-f3 round 3). `shown` alone never
      // passes: after a rollback it can hold processes no banner named (review-f3a's recipe).
      let named: [ProtectedOperation]
      if case .backgroundProcesses(let banner)? = waiting?.wait { named = banner } else { named = [] }
      episode = episode.overriding(shown.filter(named.contains).filter(isClicked))
      // On the banner of the CLI's own hook that a run went back for: the click passes the ones it named, and retire may end them (lane-mark4 item 1). The scan never lists them in `shown`.
      // One that holds the old CLI in its Stop phase ends now (lane-mark12 item 9, `endHooksToldToEnd`). Only the ones the clicked banner named (lane-mark13 item 4).
      if case .cliHelpersRunning(let helpers)? = waiting?.wait {
        let passed = helpers.filter(isClicked)
        episode = episode.overriding(passed)
        // Claude's only (lane-mark13 item 5, review-mark4 F5): Codex holds no prompt for its `notify`, so ending it at the click bought nothing, and it died even when the rotation
        // then failed. A passed one keeps the rule from before: retire ends it.
        if lineage?.active?.start.account.provider == .claude {
          // Added to the ones told before: each stays told until it is ended (lane-mark13 item 6).
          let told = passed.filter { $0.kind == .process && !$0.isGit && $0.pid != nil && $0.startMicroseconds != nil }
          hooksToEnd += told.filter { hook in !hooksToEnd.contains { $0.identity == hook.identity } }
        }
      }
      // On the sub-agents banner it passes the teammates, sub-agents and scheduled tasks that banner named: more
      // of any kind since then holds again (review-install S1).
      if case .subAgentsRunning(let dependents)? = waiting?.wait { episode = episode.overriding(dependents) }
    case .rotateNow:
      request = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    case .startFreshSession:
      request = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
      // The owner's own try, as Try Again is: the count of rollbacks the run retried starts over, so no retry
      // hold ever swallows this click (review-proc MUST-1). A full session's banner offers it, and it must
      // stay his way out: this is what keeps review-cx3 L1's intent now that the hold applies there too.
      guards = guards.endingEpisode()
    }
  }

  private func decide(_ observation: RotationObservation) async -> RotationStatus {
    let now = environment.clock.now()
    let input = PolicyInput(
      observation: observation, episode: episode, guards: guards, request: request, now: now, activeAccount: lineage?.active?.start.account,
      betweenTurnsSeenTwice: Set(betweenTurnsSeen.filter { now.timeIntervalSince($0.value) >= ProtectedOperation.heldAfter }.keys))
    isGoalCompacting = request == nil && policy.isGoalCompacting(observation)
    switch policy.decide(input) {
    case .nominal:
      // A paused reading is no news (CX8's review, R1): it has no number yet, so it can't say a rotation is no longer due. The owner's Not Now, Rotate Anyway and the notice stand, and
      // only a real count below the marks ends them. A Claude pane never pauses. A goal that compacts by itself ends the episode on any reading (G3, below).
      if let pause = observation.readingPause, !isGoalCompacting {
        if pause == .compactedNoNumberYet || observation.settings.mode == .off || observation.isOptedOut {
          // The banner's words no longer hold: the owner's /compact did shrink the session (Q117), and with rotation off nothing takes over.
          waiting = nil
        } else if episode.isHeldByOwner, let held = waiting, !held.isForced {
          // The banner stays through an Enter, which may have changed nothing, but the owner's Not Now or Cancel shows at once, as with a count. A forced rotation isn't held.
          waiting = (.pending, held.plan, .heldByOwner, held.isForced)
        }
        break
      }
      episode = .none
      // Only a live reading shows the trigger gone: one missing or stale in a long tool call keeps the count
      // (review-cl1b on rot1 (a)), or a goal flapping the reading would spend a handoff turn every try. A goal
      // that compacts by itself ends the episode too, on any reading: its turns' rollbacks leave no Try Again (G3).
      if observation.liveFraction != nil || isGoalCompacting {
        guards = guards.endingEpisode()
        if isEpisodeOpen { closedEpisodes += 1 }
        isEpisodeOpen = false
      }
      // No rotation is due: "kept working after its handoff" belonged to the episode that ended (review-rq SHOULD-1). So did a kept handoff (lane-mark12 item 9), and the hooks
      // the owner told Corc to end (lane-mark14 item 4).
      endKeptWorking()
      // The owner's Cancel at the switch kept its handoff for the next Rotate Now (lane-mark17 item 2): the session is looked at every second below the mark with no request, and that is no news.
      if keptHandoff?.isFromCancel != true { keptHandoff = nil }
      dropTheOwnersWord()
      waiting = nil
    case .waiting(let phase, let plan, let wait, let isForced):
      episode = episode.starting(at: now)
      isEpisodeOpen = true
      waiting = (phase, plan, keepingWords(wait, on: observation), isForced)
    case .start(let plan, let isForced):
      episode = episode.starting(at: now)
      isEpisodeOpen = true
      waiting = nil
      let stops = policy.stopsAtTheMark(plan, isForced: isForced, input: input)
      await begin(plan, isForced: isForced, stopsAtTheMark: stops, observation: observation, decidedAt: now)
    }
    return publish()
  }

  /// A size on its way says nothing new, so an idle wait keeps its words. Other words can change the banner's height, and so the pane's, which reopens the window: while a screen doubt stood, Codex redrew about every 3 s and the doubt's own words never settled (CX8h).
  private func keepingWords(_ wait: RotationWait, on observation: RotationObservation) -> RotationWait {
    guard observation.isSizeSettling, case .idleHold = wait, let shown = waiting?.wait, case .idleHold = shown else { return wait }
    return shown
  }

  /// lane-mark12 item 9 (headed-mark3 N3): Claude runs its Stop hooks in line, so the old CLI stays busy until they end. The owner's Rotate Anyway on a hook's hold passed it, but
  /// the safe point then waited for the busy pane, which was that same hook: "Rotate Anyway ends it." was not kept, and a second handoff turn ran once the hook ended by itself.
  /// So each hook the owner told Corc to end that still holds the old CLI in its Stop phase (the newest observation's `stopPhase`) ends now, by its identity: SIGTERM to its tree,
  /// then the SIGKILL sweep after 3 s (`RotationSessionControl.endHook(_:)`). Never git: while the CLI's own trees or the folder run git, nothing is ended yet. A passed hook that
  /// holds no Stop phase keeps today's rule: retire ends it. Off the pipeline: an end takes up to its grace.
  ///
  /// lane-mark13 item 1 (review-mark4 F1): the newest observation is up to a tick and a scan old, and a `git` the hook starts after it, one its SIGTERM trap runs, or one under its
  /// nested `claude` died in the end. So the end itself reads the hook's tree right before each signal it sends, and with a `git` in it sends none and reports it not ended. Such a
  /// hook stays told, and the next look tries again: once its `git` is gone, it ends.
  ///
  /// lane-mark13 8b (headed-mark4, a kill live): Rotate Anyway on a hold before the request SIGTERMed the live session's chrome-devtools MCP launcher, misread as a hook, before
  /// its handoff turn. So a hook ends at the click only while it keeps the CLI in the Stop phase of a turn that ended: the pane busy, and the hook one of that turn's own end batch
  /// (`ProtectedOperation.isTurnEndHook`). Every other told process is passed: the rotation goes on, and retire ends it with the old session (never a `git`).
  private func endHooksToldToEnd() {
    guard !hooksToEnd.isEmpty, let observation = lastObservation else { return }
    guard !observation.cliHelpers.contains(where: \.isGit), !observation.protectedOperations.contains(where: \.isGit) else { return }
    guard case .busy = observation.input else { return }
    // One this look doesn't list stays told (lane-mark13 item 6, review-mark4 F6): a look read before the hook showed in the Stop phase dropped the owner's word. A hook that has
    // gone is never listed again, and the list goes when the run rotates, goes back for another reason, or is cancelled.
    let ending = hooksToEnd.filter { hook in observation.stopPhase.contains { $0.identity == hook.identity && $0.isTurnEndHook } }
    let starting = ending.filter { !hooksEnding.contains($0.identity) }
    guard !starting.isEmpty else { return }
    hooksEnding.formUnion(starting.map(\.identity))
    let control = environment.control
    Task { [weak self] in
      for hook in starting {
        guard let pid = hook.pid, let start = hook.startMicroseconds else { continue }
        let isEnded = await control.endHook(AgentProcessIdentity(pid: pid, startMicroseconds: start))
        await self?.hookEndReturned(hook, isEnded: isEnded)
      }
    }
  }

  /// One told hook's end returned: an ended one is told no more, and the done note names it (lane-mark16, while the owner's word on it still stands); one left running (a `git`
  /// in its tree) stays told for the next look.
  private func hookEndReturned(_ hook: ProtectedOperation, isEnded: Bool) {
    hooksEnding.remove(hook.identity)
    guard isEnded, hooksToEnd.contains(where: { $0.identity == hook.identity }) else { return }
    hooksToEnd.removeAll { $0.identity == hook.identity }
    hooksEndedForTheClick.append(hook)
  }

  /// Notes which of what the CLI started between turns `observation` lists, and since when in a row (`betweenTurnsSeen`).
  private func noteBetweenTurns(_ observation: RotationObservation) {
    let now = environment.clock.now()
    let listed = observation.cliHelpers.filter { $0.cliOwn == .betweenTurns && !$0.isGit }.map(\.identity)
    betweenTurnsSeen = Dictionary(listed.map { ($0, betweenTurnsSeen[$0] ?? now) }, uniquingKeysWith: { first, _ in first })
  }

  /// `stopsAtTheMark`: the run stops what holds it, as the 90 % mark does (`RotationTriggerPolicy.stopsAtTheMark`).
  private func begin(_ plan: RotationPlan, isForced: Bool, stopsAtTheMark: Bool, observation: RotationObservation, decidedAt: Date) async {
    guard let active = lineage?.active else { return }
    // The session's own account, on the model it runs now: a /model change carries over (Q119).
    let target = plan.target
      ?? RotationTarget(account: active.start.account, model: observation.carried.model ?? active.start.model)
    let isFailover = target.account != active.start.account
    let interruption = RotationInterruption()
    let pending = PendingStart(plan: plan, predecessor: observation.agent, interruption: interruption)
    pendingStart = pending
    defer { pending.ended.resolve(true) }
    let decision = await environment.arbiter.acquire(isFailover ? .failover : .rotation) { [self] reason in
      interruption.fire(reason)
      await self.waitForRun()
    }
    pendingStart = nil
    // A stopper while the arbiter answered found no run to stop: it stopped this start.
    guard interruption.reason == nil else {
      if case .granted(let lease) = decision { await environment.arbiter.release(lease) }
      return
    }
    guard case .granted(let lease) = decision else {
      if case .refused(let refusal) = decision {
        waiting = (.awaitingSafePoint, plan, .otherAutomation(refusal), isForced)
      }
      return
    }
    let now = environment.clock.now()
    // A later rotation ends a Continue still held for this session, also one that rolls back: the work it would start is what this handoff says.
    dropContinue()
    if plan.initiator == .automatic { guards = guards.recordingStart(at: now) }
    if let request, request.with(origin: plan.origin) == plan { self.request = nil }
    lastRollback = nil
    stoppedPlan = nil
    hasKeySinceRunStarted = false
    adoptWarning = nil
    launchNote = nil
    stoppedNote = nil
    run = RotationRun(
      plan: plan, predecessor: observation.agent, target: target, permissionMode: observation.carried.permissionMode,
      generationReason: isFailover ? .failover : .rotation, lease: lease, isForced: isForced,
      interruption: interruption, startedAt: decidedAt, automaticStartAt: plan.initiator == .automatic ? now : nil, predecessorProvider: active.start.account.provider)
    run?.hasSeenPlanRow = observation.carried.isPlanModeShown
    run?.subAgentDoubtsLetGo = observation.subAgentDoubtsLetGo
    if stopsAtTheMark {
      // The reading as the run begins, as the pane showed it: the stopped note says it (lane-mark10 item 8, headed-mark2: "Rotated at 15%." at an 18 % reading).
      run?.markPercent = Self.percent(observation.liveFraction ?? observation.settings.hardCeiling)
      // What runs now, before the handoff request is typed, is all the run may stop, as Rotate Anyway does. For this run only: the policy decides again at the next one, and a pass that stayed
      // in the episode would stop them unasked if the reading fell below the mark. What starts later is waited for (headed-89 U6).
      run?.stoppedProcesses = observation.protectedOperations.filter(\.isStoppedAtTheMark)
    }
    runTask = Task { await self.execute() }
  }

  /// A start waiting for its arbiter lease (`pendingStart`): its plan, its predecessor, the interruption its
  /// run takes over, and its end — `interrupt` waits for that.
  struct PendingStart: Sendable {
    let plan: RotationPlan
    let predecessor: AgentRef
    let interruption: RotationInterruption
    let ended = OneShot<Bool>()
  }

  /// A successor's first live reading in its first turn: at or above pending, the handoff was large
  /// and automatic rotation holds for this generation (I16).
  private func noteFirstReading(_ observation: RotationObservation) {
    let generation = observation.agent.generation
    guard guards.firstFraction(of: generation) == nil, observation.work.turns <= 1,
          let fraction = observation.liveFraction,
          let reason = lineage?.record(of: generation)?.start.reason, reason == .rotation || reason == .failover
    else { return }
    guards = guards.withSuccessorFirstFraction(fraction, of: generation)
  }

  func holdContinue(for successor: AgentRef) {
    pendingContinue = successor
  }

  func dropContinue() {
    pendingContinue = nil
    endContinueHold()
  }

  /// One look at `successor`'s Stop phase (lane-mark12 item 5): nil when one is already in flight for it, or when this one doesn't answer within `continueLookInlineWait` (a stuck
  /// process read). Such a look stays in flight on its own task, at most one per pane, and never holds up the pipeline: its late answer lands in `continueLookEnded`.
  private func stopPhaseLook(of successor: AgentRef) async -> [ProtectedOperation]? {
    let now = environment.clock.now()
    if let running = continueLooks[successor], now.timeIntervalSince(running.startedAt) < Self.processReadDeadline { return nil }
    let found = OneShot<[ProtectedOperation]>()
    continueLooks[successor] = ContinueLook(shot: found, startedAt: now)
    let control = environment.control
    Task { [weak self] in
      found.resolve(await control.stopPhaseProcesses(of: successor))
      await self?.continueLookEnded(found, of: successor)
    }
    // An answer that came as the wait ended is this tick's own.
    let answer = await Self.firstAnswer(of: found, within: Self.continueLookInlineWait) ?? found.current
    guard continueLooks[successor]?.shot === found else { return answer }
    if answer != nil { continueLooks[successor] = nil } else { continueLooks[successor]?.isLate = true }
    return answer
  }

  /// A Continue look answered after the tick that started it went on: the next tick may look again, and its answer times the hold as any look's does.
  ///
  /// lane-mark13 item 3 (review-mark4 F3): in the App a look takes four main-actor hops, a thread and a drain, so on a busy Mac every look answered after its tick went on, and
  /// Continue never went, with no words: a new wait with no end on Claude's plain path. So a late look that finds the Stop phase clear while the fresh session's newest reading is
  /// at its prompt writes Continue now, through `writeContinue`'s own guards, as the tick would have.
  private func continueLookEnded(_ found: OneShot<[ProtectedOperation]>, of successor: AgentRef) async {
    guard let look = continueLooks[successor], look.shot === found, look.isLate else { return }
    continueLooks[successor] = nil
    guard pendingContinue == successor, run == nil, let processes = await found.wait() else { return }
    if processes.isEmpty, let latest = lastObservation, latest.agent == successor, latest.input == .atPrompt {
      await writeContinue(to: successor, after: processes)
    } else {
      _ = holdsContinue(after: processes)
    }
  }

  /// `shot`'s value, or nil when it has none within `seconds` of real time (the coordinator's clock moves by its tests' hand).
  private static func firstAnswer<Value: Sendable>(of shot: OneShot<Value>, within seconds: TimeInterval) async -> Value? {
    await withTaskGroup(of: Value?.self) { group in
      group.addTask { await shot.wait() }
      group.addTask {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  /// Whether Continue holds after a look that found `found` (lane-mark8 item 5): hooks of the successor's CLI's own still run in its Stop phase, or the look couldn't read (nil: what
  /// the last look found still counts, and with none known it holds all the same). Each hook is timed from the first look that found it; once one has held Continue for
  /// `continueHoldWordsAfter`, the banner names it, and Continue goes on waiting. A look that finds none ends the hold.
  private func holdsContinue(after found: [ProtectedOperation]?) -> Bool {
    let now = environment.clock.now()
    guard let found else { return true }
    guard !found.isEmpty else {
      endContinueHold()
      return false
    }
    continueHold = found.map { operation in
      ContinueHold(operation: operation, since: continueHold.first { $0.operation.identity == operation.identity }?.since ?? now)
    }
    let shown = continueHold.filter { now.timeIntervalSince($0.since) >= Self.continueHoldWordsAfter }.map(\.operation)
    if shown != continueHeldBy {
      continueHeldBy = shown
      publish()
    }
    return true
  }

  /// Continue waits on nothing any more: the banner's words go.
  private func endContinueHold() {
    continueHold = []
    guard !continueHeldBy.isEmpty else { return }
    continueHeldBy = []
    publish()
  }

  /// A look at the successor's Stop phase while it is not at its prompt (lane-mark10 item 4): it times each hook that holds Continue from the look that first found it, and the banner
  /// says so once one held it `continueHoldWordsAfter`. Nothing is typed: only `writeContinue` writes, at the prompt.
  func timeContinueHold() async {
    guard let successor = pendingContinue, run == nil else { return }
    let found = await stopPhaseLook(of: successor)
    guard pendingContinue == successor, run == nil else { return }
    _ = holdsContinue(after: found)
  }

  /// Writes the held Continue at the successor's at-prompt, however long that took. It goes only once, and
  /// never after input or a turn in that pane (`activity`) — one while the arbiter answered too.
  func writeContinue() async {
    guard let successor = pendingContinue, run == nil else { return }
    // Never into the successor's Stop phase (lane-mark6 item 7): its kickoff turn's end starts the owner's Stop hooks there too, and Claude would queue the Continue. It stays held, and
    // the next reading of the successor at its prompt tries again. The look is bounded, and one that can't read in time holds as one that found them still running (lane-mark8 item 5).
    let found = await stopPhaseLook(of: successor)
    await writeContinue(to: successor, after: found)
  }

  /// Writes the held Continue to `successor` after a look at its Stop phase that found `found` (nil: it couldn't read in time): a tick's look, or a late one (`continueLookEnded`).
  /// One write at a time, by the arbiter's lease: a second try while one holds it is refused, and a Continue that went is dropped before the lease goes, so a try that gets the
  /// lease next finds nothing pending (lane-mark14 item 8: this replaced a flag that no test could tell from the lease).
  private func writeContinue(to successor: AgentRef, after found: [ProtectedOperation]?) async {
    guard pendingContinue == successor, run == nil else { return }
    guard !holdsContinue(after: found) else { return }
    guard case .granted(let lease) = await environment.arbiter.acquire(.rotation) else { return }
    guard pendingContinue == successor, run == nil else {
      await environment.arbiter.release(lease)
      return
    }
    let line = RotationTemplates.continueLine(nonce: environment.makeNonce())
    let outcome = await environment.control.write(line, to: successor, lease: lease)
    if case .held = outcome {} else { dropContinue() }
    await environment.arbiter.release(lease)
  }

  // MARK: Status

  @discardableResult
  func publish() -> RotationStatus {
    let current = makeStatus()
    environment.onStatus(current)
    return current
  }

  /// "This session kept working after its handoff" speaks of one episode only: it goes when that episode ends —
  /// no rotation due any more, or Cancel — so a later, unrelated safe point never says it (review-rq SHOULD-1).
  private func endKeptWorking() {
    if lastRollback == .keptWorkingAfterHandoff { lastRollback = nil }
  }

  private func makeStatus() -> RotationStatus {
    let isContextFull = lastObservation?.isContextFull ?? false
    let isLimitBlocked = lastObservation?.input == .limitBlocked
    let rollback = lastRollback.flatMap { $0.isShown ? $0 : nil }
    if let automationOff {
      return RotationStatus(
        phase: .nominal, lastRollback: rollback, automationOff: automationOff, handoffFile: handoffFile,
        closedEpisodes: closedEpisodes)
    }
    if let run {
      return RotationStatus(
        phase: run.phase, reason: run.plan.reason, isForced: run.isForced, isContextFull: isContextFull,
        isLimitBlocked: isLimitBlocked, handoffFile: handoffFile, closedEpisodes: closedEpisodes, runWait: run.runWait,
        handoffDisplay: run.handoffDisplay)
    }
    if let waiting {
      return RotationStatus(
        phase: waiting.phase, reason: waiting.plan.reason, isForced: waiting.isForced, wait: waiting.wait,
        isContextFull: isContextFull || waiting.plan.reason == .contextFull, isLimitBlocked: isLimitBlocked,
        lastRollback: rollback, handoffFile: handoffFile, closedEpisodes: closedEpisodes, runWait: stopPhaseWait(for: waiting.wait))
    }
    let finished = phaseHistory.last.map { $0 == .rotated || $0 == .rolledBack ? $0 : .nominal } ?? .nominal
    let phase = finished == .rotated && !isRotatedShown ? .nominal : finished
    return RotationStatus(
      phase: phase, isContextFull: isContextFull, isLimitBlocked: isLimitBlocked, lastRollback: rollback,
      handoffFile: handoffFile, adoptWarning: adoptWarning, launchNote: launchNote, closedEpisodes: closedEpisodes,
      isGoalCompacting: isGoalCompacting, isWaitingAfterPlanMode: waitingAfterPlanMode != nil, isWaitingForOwner: ownerWait != nil,
      stoppedNote: stoppedNote, continueHeldBy: continueHeldBy)
  }

  /// lane-mark10 item 8 (headed-mark2 M1): a rotation that waits for the agent to pause while the pane is busy, and what the CLI started at the last turn's end still runs, says so
  /// in the run's own words: "Waiting for your CLI to finish node. Corc asks for a handoff after." Claude prints while its Stop hooks run, so Rotate Now showed "Rotating when the
  /// agent pauses." through them, where the mark's run showed these words. Only for a busy pane: every other wait keeps its words. nil otherwise.
  private func stopPhaseWait(for wait: RotationWait) -> RotationRunWait? {
    guard case .notAtPrompt = wait, let stopPhase = lastObservation?.stopPhase else { return nil }
    let running = stopPhase.filter { !episode.passes($0) }
    return running.isEmpty ? nil : RotationRunWait(step: .handoffRequest, processes: running)
  }

  static func recentSuccessorStarts(in lineage: AgentLineage, before now: Date) -> [Date] {
    lineage.generations
      .filter { ($0.start.reason == .rotation || $0.start.reason == .failover) && now.timeIntervalSince($0.startedAt) < RotationGuards.hour }
      .map(\.startedAt)
  }
}
