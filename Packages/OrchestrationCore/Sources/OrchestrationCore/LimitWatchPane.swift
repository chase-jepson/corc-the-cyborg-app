import AgentSignalsCore
import Foundation
import SessionAllocation

/// One agent pane's usage-limit watch (core-three F4, §3.10, §6). It folds the pane's signals — the
/// limit reports (`StopFailure` rate_limit, the transcript's reset time, Codex's limit records),
/// Claude's `quota_auto_resume_*` notices, the turns after a limit, the status line's rate limits
/// (PF12) — with the pane's state and the account's usage (when on), and answers with the pane's
/// `.limit` banner and what the App does.
///
/// - Nothing is ever typed into a Claude pane (A1, A2): Claude resumes on its own setting; Corc
///   only shows when, and the stale path shows the pane. No banner says "press Enter".
/// - A Codex pane gets one typed "continue" only with `codexWritesEnabled`, never under Ask me, after
///   the reset, once per reset (I14, S4's `ResumeSchedule`) — and after a wake or a clock jump only once
///   a usage reading taken since shows room.
/// - Each failed-turn kind has its own banner (I31): a usage limit here; a full context is F3's; any
///   other error is a hold reason only, until the next clean turn end.
///
/// A value: the App keeps one per pane and replaces it with each answer.
public struct LimitWatchPane: Sendable, Equatable {
  /// A limit-hit notification waits this long for the reset time (the transcript's record lands
  /// 0.1–0.3 s after `StopFailure`) before it goes without one.
  public static let noticeWait: TimeInterval = 5
  /// After a wake or a clock jump, a Codex "continue" that is due waits this long for a usage reading
  /// taken since that shows room; then the owner resumes (banner only, review-f4 MF3).
  public static let wakeReadWait: TimeInterval = 5 * 60

  public let pane: UUID
  public let subscription: Subscription
  /// The process generation whose exit evidence this watch follows. Rebound when its monitor is
  /// replaced; nil without a monitor cannot authorize exit evidence.
  public private(set) var generation: UInt64?
  public private(set) var schedule: ResumeSchedule
  /// Receipts from disk veto a matching Continue at the write decision. They do not extend the wait.
  private var spentReceipts: [UsageWindowKey] = []
  /// The limit being waited on, as every report since it started filled it in; nil when none is.
  public private(set) var hit: UsageLimitHit?
  /// What the CLI itself said about that limit, merged from its reports. The status line and usage only
  /// fill what it left out: its own window and reset always win (review-f4 B1).
  private var reported: UsageLimitHit?
  /// The first report of the block this watch handled: the pane's state names the same block until a
  /// clean turn end, and it never starts a second wait.
  private var handledBlockAt: Date?
  /// Signal order can distinguish two turns even when their recorded times tie.
  private var blockGeneration: UInt64 = 0
  private var blockID: UInt64?
  private var lastCodexTurnStartAt: Date?
  /// A natural turn's recorder identity, independent of whether it may start a wait.
  private var passiveTurnID: UInt64?
  /// When the session last resumed after a limit (Claude's fired notice, a turn, a typed "continue").
  private var resumedAt: Date?
  private var lastTurnEndAt: Date?
  private var continued: Continued?
  private var statusLine = StatusLineLimits()
  private var jitterUnit = 0.0
  private var isHitNoticeDue = false
  private var isNewHit = false
  /// The decision shown last, kept while the pane stays blocked after a typed "continue".
  private var lastShown: LimitShown?
  /// The pane's own note after the banner's words: the one Codex resume (I14).
  private var note: LimitPaneNote?
  private var isHandOffAsked = false
  private var handOffFailure: String?
  /// The latest reset time any report of this wait named, even one already past at the hit: Claude's
  /// stale path counts from it (§3.10) when a resumed turn fails on the window that just reset.
  private var reportedReset: Date?
  /// The limit already notified while the pane stays blocked: a retry that fails on it again sends no
  /// second notification (review-f4 MF2).
  private var notifiedLimit: NotifiedLimit?
  /// Corc's own typed "continue" was recorded: its "continued" notification is due.
  private var isContinuedNoticeDue = false
  /// A wake or a clock jump this Codex wait has seen no usage reading with room since (MF3).
  private var wokeAt: Date?
  /// No such reading came: the owner resumes this wait, banner only.
  private var isLeftToOwner = false
  /// The owner dismissed this wait's banner (Do Nothing): it stays down until a new limit, or until the
  /// stale path asks the owner to act.
  private var dismissal: Dismissal?
  /// The Codex turns open now, by `turn_id`: `task_started` to its `task_complete` or `turn_aborted`.
  private var openCodexTurns: Set<String> = []
  /// Codex reports a limit in a token count while the turn runs, and that turn runs on to its own clean
  /// end (probe P1, review-cxw M2): until it ends, no turn's start or end is a resume (one nested in it
  /// neither, review-cxr NIT). `limitTurns`: the turns open at the limit; empty when none was seen start.
  private var isLimitTurnRunning = false
  private var limitTurns: Set<String> = []
  /// A Claude prompt that started during this wait with its proof still to come: a prompt that looks typed holds
  /// its Enter until its transcript record says who started its turn, so its proof comes with that record, up to
  /// `AgentPaneSignals.originWaitSeconds` later, often in a later drain (V1j delta 1, lane-cl3c).
  private var heldStart: HeldStart?
  /// The failed turn the recorder still owes a look at, as the CLI reported it. It looks at once, whatever the same drain did next: its log lines and second look are worth more than a clean file (CX5, N2).
  private var owedFailureLook: UsageLimitHit?
  private var owedFailureEventIndex: Int?
  private var owedFailurePassiveID: UInt64?
  private var owedFailureTurn: FailureTurnIdentity?
  /// The current block's failed-turn report has already requested its look, including a report
  /// that fills in the window while that request is pending.
  private var hasFailureLook = false
  /// The limit a running turn reported, owed a look when that turn ends: until then its screen shows the turn's work (CX5, F3).
  private var owedEndLook: UsageLimitHit?
  private var owedEndEventIndex: Int?
  private var owedEndPassiveID: UInt64?
  /// Each role follows only its latest natural estimate. A pending or rowless capture
  /// participates in that history, but only visible rows finish its opportunity.
  private var failureLooks: [LookEpisode] = []
  private var endLooks: [LookEpisode] = []
  /// The physical lines-only opportunity is shared by failure and clean-end looks.
  private var physicalLooks: [PhysicalEpisode] = []
  /// Reservations are local to recorder effects. A callback for an older request cannot replace newer watch state.
  private var recordingRequests: [UUID: PendingLook] = [:]
  /// Delayed callbacks may finish out of order; retain the recent turns whose
  /// completed files must not be mistaken for a new screen opportunity.
  private var savedFailureTurns: [SavedFailure] = []
  /// A failed save or a replaced request still proves which earlier failure was
  /// observed. Its late report cannot fill a different turn's wait.
  private var observedFailureTurns: [FailureTurnIdentity] = []
  private var exitEvidence = ExitEvidence()

  /// The disk recorder keeps at most this many files. Keep no more passive
  /// opportunities or outstanding writes in one pane. An in-flight episode is
  /// never evicted; when all slots are reserved, the new look is skipped.
  static let recordingHistoryLimit = CodexLimitRecorder.maxFiles

  /// A snapshot for the long-lived recorder regression. It keeps no history of
  /// its own (including when Debug asks for it on every poll).
  var recordingHistoryCounts: (failure: Int, end: Int, physical: Int, pending: Int) {
    (failureLooks.count, endLooks.count, physicalLooks.count, recordingRequests.count)
  }

  var recordingReservationsAreLinked: Bool {
    recordingRequests.values.allSatisfy { request in
      (request.episodeID.map { id in failureLooks.contains { $0.id == id } || endLooks.contains { $0.id == id } } ?? true)
        && (request.physicalID.map { id in physicalLooks.contains { $0.id == id } } ?? true)
    }
  }

  private struct ExitEvidence: Sendable, Equatable {
    var monitorID: UUID?
    /// The native rollout binds its filtered limit rows to just its current task_started.
    var openTurnID: String?
    var observedAt: Date?
    var sourceBlocked = false
    var recordedTurns: [String] = []
  }
  /// When this pane last saved a screen for a failed turn that only names a limit (CX5, F4).
  private var lastOtherRecordingAt: Date?
  /// What the one Codex resume typed, for its outcome's words.
  private var typedResume = LimitResume.continueLine
  /// Only this planned write may finish the current block's owner-facing result.
  public private(set) var continueOperation: UUID?
  /// The wait this relaunched pane took back (#86 I8); nil for any other.
  private var adoption: LimitWatchAdoption?
  /// The owner's key or draft at this wait's limit, which a relaunch carries (#86 I8, review HIGH-1).
  private var ownerInputAt: Date?

  /// How many signals a held start keeps while its proof is due. Past this it is given up: the wait then ends at
  /// the turn's clean end, as for any prompt not proven the owner's.
  static let heldStartSignalLimit = 32

  private struct HeldStart: Sendable, Equatable {
    let promptID: String
    let at: Date
    /// The signals folded since it started, folded again after the resume if the proof says the owner's: a retry
    /// that fails on the limit before its proof comes gets a wait of its own (review-f4 MF1), as when the proof
    /// came with its start.
    var later: [AgentSignal] = []
  }

  private struct SavedLook: Sendable, Equatable {
    let key: UsageWindowKey
    let at: Date

    private var lastReset: Date?
    private var lastObserved: Date

    init(key: UsageWindowKey, at: Date) {
      self.key = key
      self.at = at
      lastReset = key.resetsAt
      lastObserved = at
    }

    /// A previously recorded reset retains its normal tolerance. Keys without a reset
    /// are remembered only for the shortest window.
    func matchesRecordedKey(_ other: UsageWindowKey, at now: Date) -> Bool {
      key.isSameWindow(as: other) && (key.resetsAt != nil || now.timeIntervalSince(at) < LimitWatchPane.noResetLookSpan)
    }

    /// A reported estimate can move a little every turn. Follow successive nearby
    /// estimates for one hour from the first sample. Skipping a report never extends that hour.
    mutating func followEstimate(_ other: UsageWindowKey, at now: Date) -> Bool {
      guard key.subscription == other.subscription, key.window == other.window,
        key.window == .fiveHour || key.window == .weekly,
        now >= lastObserved, now.timeIntervalSince(at) < LimitWatchPane.driftingResetLookSpan,
        let first = key.resetsAt, let previous = lastReset, let next = other.resetsAt,
        min(first, previous, next) > now,
        abs(next.timeIntervalSince(previous)) <= LimitWatchPane.maximumResetStep
      else { return false }
      lastObserved = now
      lastReset = next
      return true
    }
  }

  private struct LookEpisode: Sendable, Equatable {
    enum State: Sendable, Equatable { case pending, provisional, visible }
    let id: UUID
    var look: SavedLook
    let blockID: UInt64?
    var state: State
  }

  private struct PhysicalEpisode: Sendable, Equatable {
    let id: UUID
    var look: SavedLook
    let blockID: UInt64?
    var hasFile: Bool
    var visibleOwner: UUID? = nil
    var hasVisibleFile: Bool = false
  }

  private struct PendingLook: Sendable, Equatable {
    let episodeID: UUID?
    let physicalID: UUID?
    let kind: CodexLimitCapture.Kind
    let isFailure: Bool
    let blockID: UInt64?
    let failureTurn: FailureTurnIdentity?
    var firstLookWasTaken = false
    var selectedVisible = false
  }

  private struct SavedFailure: Sendable, Equatable {
    let turn: FailureTurnIdentity
    let blockID: UInt64?
  }

  private struct FailureTurnIdentity: Sendable, Equatable {
    let turnID: String?
    let startID: UInt64?
    let at: Date

    func matches(_ other: Self) -> Bool {
      if let turnID, let otherID = other.turnID { return turnID == otherID }
      // A missing CLI id cannot prove a new turn. A new observed start can.
      return startID == other.startID
    }

    func matchesPending(_ other: Self) -> Bool {
      if let turnID, let otherID = other.turnID { return turnID == otherID }
      // A later failure after a resume may have no observed start. While the
      // older file is still pending, its old stamp is needed to call it a repeat.
      return startID == other.startID && at == other.at
    }

    func isOlderOrAmbiguous(than other: Self) -> Bool {
      guard startID != other.startID else { return false }
      if let otherID = other.turnID { return turnID == otherID }
      // A row without a native end id at this same stamp could be this older
      // failure or the newer turn. Neither its rows nor its reset belong to the
      // newer turn on that evidence alone.
      return at == other.at
    }
  }

  private struct Continued: Sendable, Equatable {
    let at: Date
    let onItsOwn: Bool
    let byOwner: Bool
  }

  private struct Dismissal: Sendable, Equatable {
    /// The stale banner was the one dismissed.
    let wasStale: Bool
  }

  private struct NotifiedLimit: Sendable, Equatable {
    let window: UsageLimitWindow
    let resetsAt: Date?

    /// The same limit as far as anything tells: no window and no reset time that differ.
    func matches(_ hit: UsageLimitHit) -> Bool {
      let sameWindow = window == hit.window || window == .unknown || hit.window == .unknown
      guard let resetsAt, let other = hit.resetsAt else { return sameWindow }
      return sameWindow && abs(resetsAt.timeIntervalSince(other)) <= LimitWatchPane.sameResetTolerance
    }
  }

  /// Two reset times this close name one window (as S4's window key: the shortest window is 5 hours).
  static let sameResetTolerance: TimeInterval = 30 * 60
  /// A failed turn that only names a limit saves at most one file per pane in this time (CX5, F4): it can come every turn, and it isn't what Corc is there to learn.
  static let otherRecordingGap: TimeInterval = 60 * 60
  /// Minimum time between samples of a known window whose reported reset keeps changing.
  static let driftingResetLookSpan: TimeInterval = 60 * 60
  /// A larger change between consecutive estimates deserves its own sample.
  static let maximumResetStep: TimeInterval = 60 * 60
  /// How long a saved look with no reset stands for its limit: the shortest window (CX5, N1).
  static let noResetLookSpan: TimeInterval = 5 * 60 * 60

  public init(pane: UUID, subscription: Subscription, generation: UInt64? = nil, monitorID: UUID? = nil,
              timing: ResumeTiming = ResumeTiming()) {
    self.pane = pane
    self.subscription = subscription
    self.generation = generation
    exitEvidence.monitorID = monitorID
    schedule = ResumeSchedule(timing: timing)
  }

  /// A different monitor may reuse the pane and even its generation. Only N3's proof is reset;
  /// the existing wait, spent reset keys and typing decision remain intact.
  public func rebindingExit(to monitorID: UUID?, generation: UInt64?) -> LimitWatchPane {
    guard exitEvidence.monitorID != monitorID || self.generation != generation else { return self }
    var next = self
    next.generation = generation
    next.exitEvidence = ExitEvidence(monitorID: monitorID)
    return next
  }

  public var isWaiting: Bool { schedule.pending != nil }

  /// The wait it waits on now took over from before a relaunch (#86 I8).
  public var isAdopted: Bool { adoption != nil }

  /// The limit a typed resume of the adopted wait is for — the CLI's own report — which the relaunched pane's records never show (#86 I8); nil otherwise.
  public var relaunchedLimit: UsageLimitHit? { adoption != nil ? reported : nil }

  /// The wait as a relaunch takes it back (#86 I8); nil while none waits.
  public var carriedWait: LimitWatchCarriedWait? {
    guard let pending = schedule.pending, let reported, let hit else { return nil }
    var gaveUp: LimitWatchCarriedWait.Resume?
    if case .continueGaveUp(let resume) = note { gaveUp = .init(resume) }
    return LimitWatchCarriedWait(
      reported: reported, hit: hit, reportedReset: reportedReset, jitterUnit: jitterUnit, pending: pending, resumed: schedule.resumed,
      lastClaudeNotice: schedule.lastClaudeNotice, dismissedStale: dismissal?.wasStale, isLeftToOwner: isLeftToOwner, gaveUp: gaveUp,
      ownerInputAt: ownerInputAt)
  }

  /// Restore the conversation's denial-only receipts alongside any adopted wait.
  public func retainingSpentResets(_ keys: [UsageWindowKey]) -> LimitWatchPane {
    var next = self
    next.spentReceipts = keys
    return next
  }

  /// This new pane of a relaunched conversation takes back the wait the conversation had (#86 I8): the same limit, owner, due time,
  /// first busy look, dismissal and resumed resets. No notice and no recorder look again. Only a wait on this pane's account.
  public func adopting(_ carried: LimitWatchCarriedWait, at clock: ResumeClock) -> LimitWatchPane {
    guard carried.subscription == subscription, carried.hit.subscription == subscription else { return self }
    var next = self
    next.reported = carried.reported
    next.hit = carried.hit
    next.reportedReset = carried.reportedReset
    next.jitterUnit = carried.jitterUnit
    next.handledBlockAt = carried.reported.observedAt
    next.blockGeneration += 1
    next.blockID = next.blockGeneration
    next.schedule = ResumeSchedule(timing: schedule.timing, resumed: carried.resumed)
      .restoring(carried.pending, lastClaudeNotice: carried.lastClaudeNotice, at: clock)
    next.dismissal = carried.dismissedStale.map { Dismissal(wasStale: $0) }
    next.isLeftToOwner = carried.isLeftToOwner
    next.note = carried.gaveUp.map { .continueGaveUp($0.resume) }
    next.ownerInputAt = carried.ownerInputAt
    // The owner's key at the limit held the typed resume in the old pane; it holds here too: the owner resumes, in today's words (HIGH-1).
    if carried.ownerInputAt != nil, carried.pending.owner == .typedContinue {
      next.isLeftToOwner = true
      next.note = .continueGaveUp(carried.gaveUp?.resume ?? .continueLine)
    }
    next.notifiedLimit = NotifiedLimit(window: carried.hit.window, resetsAt: carried.hit.resetsAt)
    next.hasFailureLook = true
    let runsOutAt = carried.pending.continueDue.map { max($0, carried.pending.firstDueLook ?? $0).addingTimeInterval(schedule.timing.paneWait) }
    next.adoption = LimitWatchAdoption(at: clock.wall, expiresAt: carried.expiresAt, runsOutAt: runsOutAt)
    return next
  }

  // MARK: Updates

  /// Folds one drain's findings (none for a timer tick) and the pane's state now.
  public func updating(
    with events: [PaneSignalEvent], facts: LimitWatchFacts, recordsExitEvidence: Bool = true
  ) -> (watch: LimitWatchPane, effects: LimitWatchEffects) {
    let folded = folding(events, facts: facts, recordsExitEvidence: recordsExitEvidence)
    return folded.watch.advancing(folded.effects, facts: facts)
  }

  /// `updating`, with the screen verdict for a due "continue" asked of the watch AFTER this drain's events folded in (#86 I9): a limit
  /// learned in this same drain, whose continue is already due, is asked about too. `check` reads only the folded watch, and no key is
  /// spent before it answers. Its answer replaces the facts' `continueHold` and `continueResume`.
  public func updating(
    with events: [PaneSignalEvent], facts: LimitWatchFacts,
    recordingFromCurrentMonitor: Bool = true,
    recordsExitEvidence: Bool = true,
    askingContinue check: (LimitWatchPane) -> (hold: LimitContinueHold?, resume: LimitResume)
  ) -> (watch: LimitWatchPane, effects: LimitWatchEffects) {
    let folded = folding(events, facts: facts,
      recordsExitEvidence: recordsExitEvidence && recordingFromCurrentMonitor)
    let answer = check(folded.watch)
    let step = folded.watch.advancing(folded.effects, facts: facts.askingContinue(hold: answer.hold, resume: answer.resume))
    guard !recordingFromCurrentMonitor else { return step }
    var effects = step.effects
    effects.recordLimitScreen = nil
    return (step.watch.restoringRecording(from: self), effects)
  }

  /// The first half of `updating`: the events and the pane's state fold in; nothing is decided or typed. It can spend a Codex reset key when
  /// the owner resumed (`endWait`), and it can post notices; it spends none for a typed "continue" (that is `advancing`'s).
  private func folding(
    _ events: [PaneSignalEvent], facts: LimitWatchFacts, recordsExitEvidence: Bool
  ) -> (watch: LimitWatchPane, effects: LimitWatchEffects) {
    var next = self
    next.isNewHit = false
    var effects = LimitWatchEffects()
    let ownerPrompts = Set(events.compactMap { event -> Date? in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.at
    })
    let priorEvidence = next.exitEvidence
    for (index, event) in events.enumerated() {
      next.fold(event, eventIndex: index, ownerPrompts: ownerPrompts, facts: facts, effects: &effects)
    }
    next.reconcile(with: facts)
    if !recordsExitEvidence {
      next.exitEvidence = priorEvidence
      effects.recordLimitExit = nil
    }
    return (next, effects)
  }

  /// The second half: what the folded watch decides.
  private func advancing(
    _ folded: LimitWatchEffects, facts: LimitWatchFacts
  ) -> (watch: LimitWatchPane, effects: LimitWatchEffects) {
    var next = self
    var effects = folded
    next.advance(facts, effects: &effects)
    return (next, effects)
  }

  /// A banner button on this pane's limit banner. Show Pane focuses the pane and does nothing else
  /// (A1, A2); Turn On Usage is the owner's own click (P3-Q5). Nothing here types.
  public func performing(_ action: AutomationBannerAction) -> LimitWatchEffects {
    var effects = LimitWatchEffects(banner: .unchanged)
    switch action {
    case .showPane: effects.focusPane = true
    case .turnOnUsage: effects.turnOnUsage = true
    default: break
    }
    return effects
  }

  /// What came of the typed resume at `date`. Its write result only changes owner-facing words;
  /// the schedule has already spent this reset's one write (I14). Only a recorded turn is "continued".
  func notingContinueOutcome(_ outcome: AutomationWriteOutcome, at date: Date) -> LimitWatchPane {
    guard let continueOperation else { return self }
    return notingContinueOutcome(outcome, for: continueOperation, at: date)
  }

  /// A delayed result belongs to one planned write, even if another limit has since reached this pane.
  public func notingContinueOutcome(
    _ outcome: AutomationWriteOutcome, for operation: UUID, at date: Date
  ) -> LimitWatchPane {
    guard continueOperation == operation else { return self }
    var next = self
    next.continueOperation = nil
    if let failure = LimitContinueFailure(outcome) {
      next.note = .typedContinueFailed(failure, resume: typedResume)
    } else {
      next.continued = Continued(at: date, onItsOwn: false, byOwner: false)
      next.isContinuedNoticeDue = true
    }
    return next
  }

  /// A stopped service cannot let an old task finish an operation after it starts again.
  public func cancellingContinueOperation() -> LimitWatchPane {
    var next = self
    next.continueOperation = nil
    return next
  }

  /// Convenience for the package's synchronous test callers.
  func notingContinueOutcome(failure: String?, at date: Date) -> LimitWatchPane {
    notingContinueOutcome(failure.map(AutomationWriteOutcome.notWritten) ?? .recorded(at: date), at: date)
  }

  /// The first look's screen is provisional until the delayed look selects a
  /// screen. Once taken, another natural turn may reserve its own opportunity.
  public func notingRecordingFirstLook(_ request: LimitScreenRecordingRequest) -> LimitWatchPane {
    guard var pending = recordingRequests[request.id], pending.kind == request.kind else { return self }
    var next = self
    pending.firstLookWasTaken = true
    next.recordingRequests[request.id] = pending
    return next
  }

  /// Reserve the selected delayed screen before queueing its disk write. A newer
  /// natural report can then keep its metadata but cannot select a second screen.
  public func notingRecordingSelection(_ request: LimitScreenRecordingRequest, hasRows: Bool)
    -> (watch: LimitWatchPane, maySaveRows: Bool, waitsForVisibleSave: Bool) {
    guard var pending = recordingRequests[request.id], pending.kind == request.kind else { return (self, false, false) }
    var next = self
    if hasRows, let physicalID = pending.physicalID,
      let index = next.physicalLooks.firstIndex(where: { $0.id == physicalID }) {
      if next.physicalLooks[index].hasVisibleFile { return (next, false, false) }
      if let owner = next.physicalLooks[index].visibleOwner, owner != request.id {
        return (next, false, true)
      }
      next.physicalLooks[index].visibleOwner = request.id
    }
    pending.selectedVisible = hasRows
    next.recordingRequests[request.id] = pending
    return (next, true, false)
  }

  /// Completes only this recorder request. A failed or skipped look is retried only by another natural
  /// limit report; ticks do not chase the pane. A saved lines-only file may later gain a separate visible file.
  public func notingRecordingOutcome(
    _ request: LimitScreenRecordingRequest, savedName: String?, hasRows: Bool
  ) -> LimitWatchPane {
    guard let pending = recordingRequests[request.id], pending.kind == request.kind else { return self }
    var next = self
    next.recordingRequests[request.id] = nil
    if let physicalID = pending.physicalID,
      let index = next.physicalLooks.firstIndex(where: { $0.id == physicalID }) {
      if savedName != nil && !hasRows { next.physicalLooks[index].hasFile = true }
      if savedName != nil && hasRows { next.physicalLooks[index].hasVisibleFile = true }
      if next.physicalLooks[index].visibleOwner == request.id {
        next.physicalLooks[index].visibleOwner = nil
      }
    }
    if let episodeID = pending.episodeID {
      var looks = pending.isFailure ? next.failureLooks : next.endLooks
      if let index = looks.firstIndex(where: { $0.id == episodeID }) {
        if savedName != nil && hasRows {
          looks[index].state = .visible
        } else if looks[index].state != .visible {
          looks[index].state = next.recordingRequests.values.contains { $0.episodeID == episodeID } ? .pending : .provisional
        }
      }
      if pending.isFailure { next.failureLooks = looks } else { next.endLooks = looks }
    }
    if savedName == nil, pending.kind == .otherFailure { next.lastOtherRecordingAt = nil }
    if savedName != nil, pending.kind == .usageLimit, pending.isFailure,
      let failureTurn = pending.failureTurn,
      !next.savedFailureTurns.contains(where: { $0.turn.matches(failureTurn) }) {
      let saved = SavedFailure(turn: failureTurn, blockID: pending.blockID)
      next.savedFailureTurns = Array((next.savedFailureTurns + [saved]).suffix(32))
    }
    if (savedName == nil || !hasRows), pending.kind == .usageLimit, pending.isFailure,
      next.blockID == pending.blockID {
      next.hasFailureLook = false
    }
    return next
  }

  /// A service stop cancels in-flight reservations without forgetting completed or
  /// provisional evidence. Late callbacks carry IDs that can no longer spend a key.
  public func cancellingRecordingRequests() -> LimitWatchPane {
    var next = self
    for (id, pending) in recordingRequests {
      next = next.notingRecordingOutcome(
        LimitScreenRecordingRequest(id: id, kind: pending.kind, needsVisibleFirstLook: false,
          source: pending.isFailure ? .failedTurn : .cleanEnd),
        savedName: nil, hasRows: false)
    }
    return next
  }

  /// A new monitor on the same pane ID starts its own recorder history. This touches only the
  /// recording controls; the limit wait, banner, and typing decisions remain as they were.
  public func resettingRecordingForNewMonitor() -> LimitWatchPane {
    var next = self
    next.failureLooks = []
    next.endLooks = []
    next.physicalLooks = []
    next.recordingRequests = [:]
    next.owedFailureLook = nil
    next.owedFailureEventIndex = nil
    next.owedFailurePassiveID = nil
    next.owedFailureTurn = nil
    next.owedEndLook = nil
    next.owedEndEventIndex = nil
    next.owedEndPassiveID = nil
    next.hasFailureLook = false
    next.savedFailureTurns = []
    next.observedFailureTurns = []
    next.lastOtherRecordingAt = nil
    return next
  }

  /// A replaced monitor's poll still drives the watch's ordinary effects. Its recorder
  /// reservations, owed looks and completion keys must not become this monitor's history.
  private func restoringRecording(from prior: LimitWatchPane) -> LimitWatchPane {
    var next = self
    next.failureLooks = prior.failureLooks
    next.endLooks = prior.endLooks
    next.physicalLooks = prior.physicalLooks
    next.recordingRequests = prior.recordingRequests
    next.owedFailureLook = prior.owedFailureLook
    next.owedFailureEventIndex = prior.owedFailureEventIndex
    next.owedFailurePassiveID = prior.owedFailurePassiveID
    next.owedFailureTurn = prior.owedFailureTurn
    next.owedEndLook = prior.owedEndLook
    next.owedEndEventIndex = prior.owedEndEventIndex
    next.owedEndPassiveID = prior.owedEndPassiveID
    next.hasFailureLook = prior.hasFailureLook
    next.savedFailureTurns = prior.savedFailureTurns
    next.observedFailureTurns = prior.observedFailureTurns
    next.lastOtherRecordingAt = prior.lastOtherRecordingAt
    return next
  }

  /// The owner dismissed this pane's limit banner (Do Nothing; the board no longer holds it). The watch
  /// stays quiet — a changed button or reading brings nothing back — until a new limit, or until the
  /// stale path starts, which asks the owner to act.
  public func notingDismissed() -> LimitWatchPane {
    var next = self
    next.dismissal = Dismissal(wasStale: lastShown?.response.banner.detail == .didNotContinue)
    return next
  }

  /// A handoff did not finish (F5): the session waits for the reset instead, and the banner says why.
  public func notingHandOffFailure(_ reason: String) -> LimitWatchPane {
    var next = self
    next.handOffFailure = reason
    return next
  }

  /// Why Resume can't run now; nil when it can. Resume only focuses the pane.
  public static func resumeRefusal(_ state: AgentInputState) -> String? {
    switch state {
    case .limitBlocked: nil
    case .starting: notStartedTurn
    default: "This session isn't at a usage limit."
    }
  }

  /// Why the App's own check refuses the typed "continue" after its key was spent (#86 I4); nil when the switches allow it. The note
  /// goes through `notingContinueOutcome`, so the banner says why and the reset is not typed again (I14).
  /// Reasons read after the banner's no-write lead. A nil `provider` is a pane whose account is gone.
  public static func continueSwitchRefusal(provider: Provider?, capabilities: ResumeCapabilities, policy: LimitPolicy) -> String? {
    guard let provider else { return "the session's account isn't known" }
    if provider != .codex { return "this isn't a Codex session" }
    if !capabilities.codexWritesEnabled { return "Type into Codex sessions is off" }
    if !capabilities.codexLimitContinue { return "typing “continue” after a limit is off" }
    if policy == .ask { return "“When a session hits its limit” is set to Ask me" }
    return nil
  }

  /// `.starting`: no record since the CLI started. True of a fresh session and of a relaunched one, whose conversation has turns from before (#89).
  public static let notStartedTurn = "This session hasn't finished a turn since Corc started it."

  // MARK: Signals

  private mutating func fold(
    _ event: PaneSignalEvent, eventIndex: Int, ownerPrompts: Set<Date>, facts: LimitWatchFacts, effects: inout LimitWatchEffects
  ) {
    switch event {
    case .statusLine(let sample):
      statusLine = StatusLineLimits(
        fiveHour: sample.fiveHour ?? statusLine.fiveHour, sevenDay: sample.sevenDay ?? statusLine.sevenDay)
    case .signal(let signal):
      if isCodex, case .turnFailed(let failure) = signal.kind, case .usageLimit(let report) = failure.kind {
        let incoming = FailureTurnIdentity(turnID: failure.turnID, startID: passiveTurnID, at: signal.at)
        if isWaiting, let hit, signal.at < hit.observedAt {
          // A report stamped before this wait cannot add its reset to it, even
          // after its older recorder identity has left the bounded history.
          return
        }
        let pending = recordingRequests.values.compactMap { request -> SavedFailure? in
          guard request.kind == .usageLimit, request.isFailure, let turn = request.failureTurn else { return nil }
          return SavedFailure(turn: turn, blockID: request.blockID)
        }
        let owed = owedFailureTurn.map { SavedFailure(turn: $0, blockID: blockID) }
        let inFlight = pending + (owed.map { [$0] } ?? [])
        let retained = savedFailureTurns + inFlight
        if (observedFailureTurns + retained.map(\.turn))
          .contains(where: { $0.isOlderOrAmbiguous(than: incoming) }) {
          // An old native id proves this is stale. Without an end id, a tied
          // stamp is ambiguous; it must not consume the newer start or its rows.
          return
        }
        if let prior = savedFailureTurns.first(where: { $0.turn.matches(incoming) })
          ?? inFlight.first(where: { $0.turn.matchesPending(incoming) }) {
          // A repeated report for this turn may fill only this turn's wait.
          if isWaiting, let blockID, prior.blockID == blockID, prior.turn.startID == passiveTurnID {
            _ = noteReport(report, at: signal.at, facts: facts)
          }
          return
        }
      }
      noteSinceHeldStart(signal)
      fold(signal, eventIndex: eventIndex, isOwnerPrompt: ownerPrompts.contains(signal.at), facts: facts, effects: &effects)
      foldExitEvidence(signal)
    case .prompt(let prompt):
      proveHeldStart(prompt, facts: facts, effects: &effects)
    case .codexThreadSwitched:
      invalidateExitSource()
    case .codexRolloutReset:
      invalidateExitSource()
    case .processExited(let exit):
      // The exit is the watched child process's own observation, after its file was drained. Do
      // not turn it into a screen look or a turn end. An adopted wait has no turn in this process.
      guard isCodex, adoption == nil, facts.state == .exited, exit.pane == pane,
        let generation, generation == exit.generation,
        (exitEvidence.monitorID == nil || exitEvidence.monitorID == exit.monitorID),
        exit.subscription == subscription, let turnID = exit.turnID, UUID(uuidString: turnID) != nil,
        !exit.limitLines.isEmpty,
        exitEvidence.openTurnID == turnID, let observedAt = exitEvidence.observedAt,
        exit.at >= observedAt, !exitEvidence.recordedTurns.contains(turnID)
      else { break }
      exitEvidence.recordedTurns = Array((exitEvidence.recordedTurns + [turnID]).suffix(32))
      effects.recordLimitExit = exit
    case .turn, .stopReply, .codexGoalTurnStarted:
      break
    }
  }

  private mutating func invalidateExitSource() {
    let monitorID = exitEvidence.monitorID
    exitEvidence = ExitEvidence(monitorID: monitorID, sourceBlocked: isWaiting)
  }

  private mutating func foldExitEvidence(_ signal: AgentSignal) {
    guard isCodex else { return }
    switch signal.kind {
    case .turnStarted(let id, _):
      // The rollout reader drops the previous turn's rows on every start, even a repeated or unnamed one.
      exitEvidence.openTurnID = id.flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
      exitEvidence.observedAt = nil
    case .limitReported(let report):
      if report.subscription == subscription, isWaiting, !exitEvidence.sourceBlocked, exitEvidence.openTurnID != nil {
        exitEvidence.observedAt = report.observedAt
      }
    case .turnEnded, .turnAborted, .turnFailed, .sessionEnded:
      exitEvidence.openTurnID = nil
      exitEvidence.observedAt = nil
    default: break
    }
  }

  private mutating func fold(
    _ signal: AgentSignal, eventIndex: Int, isOwnerPrompt: Bool, facts: LimitWatchFacts, effects: inout LimitWatchEffects
  ) {
    switch signal.kind {
    case .turnFailed(let failure):
      // A failed turn is over, and every turn open with it (the input state machine's rule).
      openCodexTurns = []
      isLimitTurnRunning = false
      if case .usageLimit(let report) = failure.kind {
        let passiveID = passiveRecordingID(at: signal.at)
        let failureTurn = FailureTurnIdentity(turnID: failure.turnID, startID: passiveTurnID, at: signal.at)
        if isCodex, !observedFailureTurns.contains(where: { $0.matches(failureTurn) && $0.at == signal.at }) {
          observedFailureTurns = Array((observedFailureTurns + [failureTurn]).suffix(32))
        }
        let accepted = noteReport(report, at: signal.at, facts: facts)
        if accepted || passiveID != nil {
          if !hasFailureLook || passiveID != nil {
            owedFailureLook = report
            owedFailureEventIndex = eventIndex
            owedFailurePassiveID = passiveID
            owedFailureTurn = failureTurn
          }
          if accepted { hasFailureLook = true }
          owedEndLook = nil
          owedEndEventIndex = nil
          owedEndPassiveID = nil
        }
      }
      // A word Corc doesn't read as a usage limit, that still names one: Codex renamed it, or it's a rate limit. The recorder is how
      // Corc learns a real limit's screen (CX5, D5). The hold stays a failed turn's.
      if isCodex, failure.kind == .other, Self.namesALimit(failure), isOtherRecordingDue(at: facts.clock.wall) {
        if let request = makeRecordingRequest(kind: .otherFailure, look: nil, isFailure: true,
          at: facts.clock.wall, sourceEventIndex: eventIndex) {
          lastOtherRecordingAt = facts.clock.wall
          setRecordingRequest(request, effects: &effects)
        }
      }
      if isCodex { lastCodexTurnStartAt = nil }
    case .limitReported(let report):
      let passiveID = passiveRecordingID(at: signal.at)
      let accepted = noteReport(report, at: signal.at, facts: facts, isTurnRunning: isCodex)
      if let passiveID {
        owedEndLook = report
        owedEndPassiveID = passiveID
      } else if accepted, !isLimitTurnRunning, owedEndLook == nil, let reported {
        let natural = report.window == .unknown && report.resetsAt == nil ? reported : report
        let key = UsageWindowKey(subscription: natural.subscription, window: natural.window, resetsAt: natural.resetsAt)
        // A natural report after a lines-only save can supply the rows it lacked. The
        // original turn's screen is still never sampled while that turn is running.
        let role = Self.matchingRole(key, in: &endLooks, at: facts.clock.wall)
        let physical = Self.matchingPhysical(key, in: &physicalLooks, at: facts.clock.wall)
        if role.map({ endLooks[$0].state == .provisional }) == true
          || physical.map({ physicalLooks[$0].hasFile }) == true {
          owedEndLook = natural
        }
      }
      if owedEndLook != nil { owedEndEventIndex = eventIndex }
    case .notice(.autoResume(let notice)):
      // Disabled or stale: Claude waits at its limit screen, a usage limit even with no `StopFailure`.
      if notice != .fired {
        let report = UsageLimitHit(subscription: subscription, window: .unknown, resetsAt: nil, observedAt: signal.at)
        noteReport(report, at: signal.at, facts: facts)
        schedule = schedule.claudeNoticed(notice)
      } else if isWaiting {
        endWait()
        resumed(at: signal.at, onItsOwn: true, byOwner: false, facts, &effects)
      }
    case .promptSubmitted, .turnStarted:
      heldStart = nil
      if isCodex, case .turnStarted = signal.kind {
        lastCodexTurnStartAt = signal.at
        blockGeneration += 1
        passiveTurnID = blockGeneration
      }
      if isCodex, case .turnStarted(let turnID?, _) = signal.kind { openCodexTurns.insert(turnID) }
      // A Claude prompt with no proof it is the owner's — a cron fire, say — goes in whether or not the limit
      // lifted: as a background task's turn, only its clean end is a resume (review-flag1 OOS-1). Its proof may
      // still come: its start is held until it does.
      guard isCodex || isOwnerPrompt else { return holdStart(signal) }
      guard isWaiting, !isLimitTurnRunning, let hit, signal.at >= hit.observedAt else { return }
      endWait()
      // A Codex resume is the owner's: its rollout's prompt proof never shares a stamp with
      // `task_started`, and Corc's own "continue" ends its wait when it is typed (review-f4 MF2).
      resumed(at: signal.at, onItsOwn: false, byOwner: isCodex || isOwnerPrompt, facts, &effects)
    case .automaticPrompt, .automaticPromptRecorded:
      // A Claude background task's own turn (V1h V2) starts whether or not the limit lifted: no resume. Its
      // clean end is one; its failure on the limit keeps this wait (lane-cl2's question).
      break
    case .turnEnded(let end):
      if owedEndLook != nil { owedEndEventIndex = eventIndex }
      heldStart = nil
      lastTurnEndAt = max(signal.at, lastTurnEndAt ?? signal.at)
      if isCodex { lastCodexTurnStartAt = nil }
      if isCodex, closesCodexTurn(end.turnID) { return }
      guard isWaiting, let hit, signal.at >= hit.observedAt else { return }
      endWait()
      resumed(at: signal.at, onItsOwn: false, byOwner: isCodex, facts, &effects)
    case .turnAborted(let turnID):
      if owedEndLook != nil { owedEndEventIndex = eventIndex }
      if isCodex { _ = closesCodexTurn(turnID) }
      if isCodex { lastCodexTurnStartAt = nil }
    case .sessionEnded:
      heldStart = nil
      openCodexTurns = []
      isLimitTurnRunning = false
      lastCodexTurnStartAt = nil
    default:
      break
    }
  }

  /// A Claude prompt that started during the wait with no proof yet: its Enter waits for its transcript record
  /// (`AgentPaneSignals`), and its prompt event — with its proof — comes with it. One that is never the owner's
  /// drops it when that prompt event comes.
  private mutating func holdStart(_ signal: AgentSignal) {
    guard !isCodex, case .promptSubmitted(let id?, _) = signal.kind, isWaiting, !isLimitTurnRunning, let hit,
      signal.at >= hit.observedAt
    else { return }
    heldStart = HeldStart(promptID: id, at: signal.at)
  }

  private mutating func noteSinceHeldStart(_ signal: AgentSignal) {
    guard var held = heldStart else { return }
    held.later.append(signal)
    heldStart = held.later.count > Self.heldStartSignalLimit ? nil : held
  }

  /// A held start's proof is its hook line's prompt event: the same prompt id and the same stamp. (A prompt typed
  /// into that turn carries its id too, never its stamp.) The owner's: the wait ends as of that start, as when the
  /// proof came with it, and what came since is folded again after it. Not the owner's: nothing changes.
  private mutating func proveHeldStart(
    _ prompt: PanePrompt, facts: LimitWatchFacts, effects: inout LimitWatchEffects
  ) {
    guard let held = heldStart, prompt.promptID == held.promptID, prompt.at == held.at else { return }
    heldStart = nil
    guard prompt.isOwnerProven, isWaiting, !isLimitTurnRunning, let hit, held.at >= hit.observedAt else { return }
    endWait()
    resumed(at: held.at, onItsOwn: false, byOwner: true, facts, &effects)
    for signal in held.later { fold(signal, eventIndex: -1, isOwnerPrompt: false, facts: facts, effects: &effects) }
  }

  /// Closes Codex turn `id`; true while the limit's own turn ran, so this end or abort is no resume. The
  /// first end after a limit whose turn was never seen start is that turn's own; an end of a turn not
  /// open at the limit, before it ends, is a nested one.
  private mutating func closesCodexTurn(_ id: String?) -> Bool {
    if let id { openCodexTurns.remove(id) }
    guard isLimitTurnRunning else { return false }
    if limitTurns.isEmpty {
      isLimitTurnRunning = false
    } else if let id, limitTurns.remove(id) != nil, limitTurns.isEmpty {
      isLimitTurnRunning = false
    }
    return true
  }

  /// A limit report. A report older than the last clean turn end is about a limit that is over (the
  /// input state machine's rule); one after a resume is a new limit.
  /// `isTurnRunning`: the turn that reported it runs on (a Codex token count). False when the report is about a limit that is over.
  @discardableResult
  private mutating func noteReport(_ report: UsageLimitHit, at: Date, facts: LimitWatchFacts,
    isTurnRunning: Bool = false) -> Bool {
    if let lastTurnEndAt, at < lastTurnEndAt { return false }
    // A limit the relaunched pane reports is its own, with the CLI's new reset: never merged into the wait from before (#86 I8).
    if adoption != nil { endAdoption() }
    if isWaiting {
      merge(report, facts: facts)
      return true
    }
    if let resumedAt, at <= resumedAt { return false }
    startWaiting(report, facts: facts, isTurnRunning: isTurnRunning)
    return true
  }

  /// A second, actually started Codex turn can be sampled even when its rounded
  /// stamp equals the resume. It cannot reopen the active wait at that stamp.
  private func passiveRecordingID(at date: Date) -> UInt64? {
    guard isCodex, !isWaiting, let resumedAt, date == resumedAt,
      lastCodexTurnStartAt == date else { return nil }
    return passiveTurnID
  }

  private var isCodex: Bool { subscription.provider == .codex }

  /// The failed turn's word or its words name a limit (CX5, N6).
  private static func namesALimit(_ failure: TurnFailure) -> Bool {
    CodexRolloutRecordParser.namesALimit(failure.error) || failure.message.map(CodexRolloutRecordParser.namesALimit) == true
  }

  private func isOtherRecordingDue(at now: Date) -> Bool {
    lastOtherRecordingAt.map { now.timeIntervalSince($0) >= Self.otherRecordingGap } ?? true
  }

  /// A Codex wait with no reset the CLI itself reported, after the hit (CX5, F2). Usage may fill the banner's time, but only the CLI's own ever types: this wait is the owner's.
  private var isResetNotTheCLIs: Bool {
    isCodex && reported.flatMap { Self.upcoming($0.resetsAt, after: $0.observedAt) } == nil
  }

  /// The session resumed after its limit. Claude: the wait just ends — Claude is never typed into, so
  /// "once per reset" has nothing to guard, and a retry that fails on the same window needs a wait of
  /// its own, stale path included (review-f4 MF1). Codex: the reset is marked resumed, so no "continue"
  /// is ever typed for it (I14).
  private mutating func endWait() {
    schedule = isCodex ? schedule.resumeSeen() : schedule.cleared()
  }

  private mutating func resumed(
    at date: Date, onItsOwn: Bool, byOwner: Bool, _ facts: LimitWatchFacts, _ effects: inout LimitWatchEffects
  ) {
    resumedAt = date
    continued = Continued(at: date, onItsOwn: onItsOwn, byOwner: byOwner)
    // A resume before the hit's own notice went: neither is sent (the owner saw no limit to clear).
    let wasNotified = !isHitNoticeDue
    isHitNoticeDue = false
    guard wasNotified, !byOwner, let hit else { return }
    effects.notices.append(
      LimitWatchText.continuedNotice(
        pane: pane, paneName: facts.paneName, hit: hit, at: date, onItsOwn: onItsOwn, text: facts.timeText))
  }

  // MARK: The block

  /// The pane's state is the truth about the block: it fills in the hit (the transcript's reset time),
  /// starts a wait the signals did not, and ends the wait when the block clears.
  private mutating func reconcile(with facts: LimitWatchFacts) {
    guard case .usageLimit(let blocked) = FailedTurnBanner(facts.state) else {
      // An adopted wait lives while the relaunched pane is still as it started: no turn has ended in it, and none runs (#86 I8).
      if adoption != nil, lastTurnEndAt == nil, LimitWatchAdoption.keepsWaiting(facts.state) { return }
      if isWaiting { schedule = schedule.cleared() }
      return endBlock(preserveExitEvidence: facts.state == .exited)
    }
    if adoption != nil { endAdoption() }
    if isWaiting {
      if let hit, blocked.observedAt >= hit.observedAt { merge(blocked, facts: facts) }
    } else if blocked.observedAt != handledBlockAt, resumedAt.map({ blocked.observedAt > $0 }) ?? true {
      // A block no signal here reported: a Codex turn known open may be the limit's own, and so may one the
      // pane's state machine says runs, though this watch never saw it start (review-cx6).
      let isTurnRunning = isCodex && (!openCodexTurns.isEmpty || facts.turnSettle == .turnRunning)
      startWaiting(blocked, facts: facts, isTurnRunning: isTurnRunning)
    }
  }

  private mutating func startWaiting(_ report: UsageLimitHit, facts: LimitWatchFacts, isTurnRunning: Bool) {
    isLimitTurnRunning = isTurnRunning
    exitEvidence.sourceBlocked = false
    limitTurns = isTurnRunning ? openCodexTurns : []
    ownerInputAt = nil
    reported = report
    owedEndLook = report
    owedEndEventIndex = nil
    hasFailureLook = false
    dismissal = nil
    let filled = filling(report, facts)
    jitterUnit = facts.jitterUnit
    hit = filled
    handledBlockAt = report.observedAt
    blockGeneration += 1
    blockID = blockGeneration
    schedule = schedule.waiting(
      for: filled, capabilities: facts.capabilities, policy: facts.policy, jitterUnit: jitterUnit, at: facts.clock)
    reportedReset = report.resetsAt
    continued = nil
    isContinuedNoticeDue = false
    continueOperation = nil
    lastShown = nil
    note = nil
    isHandOffAsked = false
    handOffFailure = nil
    wokeAt = nil
    isLeftToOwner = false
    isHitNoticeDue = true
    isNewHit = true
  }

  /// A later report of the same limit fills in what the first lacked: its window, its reset time.
  private mutating func merge(_ report: UsageLimitHit, facts: LimitWatchFacts) {
    guard let reported else { return }
    reportedReset = report.resetsAt ?? reportedReset
    let window = reported.window == .unknown ? report.window : reported.window
    let reset = Self.upcoming(reported.resetsAt, after: reported.observedAt)
      ?? Self.upcoming(report.resetsAt, after: reported.observedAt)
    let merged = UsageLimitHit(subscription: reported.subscription, window: window, resetsAt: reset, observedAt: reported.observedAt)
    self.reported = merged
    // The CLI may add the actual window/reset before the two app looks finish.
    // Rekey only an unlabelled observation; a later estimate must not rewind a cursor.
    let key = UsageWindowKey(subscription: merged.subscription, window: merged.window, resetsAt: merged.resetsAt)
    for index in failureLooks.indices where failureLooks[index].blockID == blockID {
      if failureLooks[index].look.key.window == .unknown || failureLooks[index].look.key.resetsAt == nil {
        failureLooks[index].look = SavedLook(key: key, at: failureLooks[index].look.at)
      }
    }
    for index in endLooks.indices where endLooks[index].blockID == blockID {
      if endLooks[index].look.key.window == .unknown || endLooks[index].look.key.resetsAt == nil {
        endLooks[index].look = SavedLook(key: key, at: endLooks[index].look.at)
      }
    }
    for index in physicalLooks.indices where physicalLooks[index].blockID == blockID {
      if physicalLooks[index].look.key.window == .unknown || physicalLooks[index].look.key.resetsAt == nil {
        physicalLooks[index].look = SavedLook(key: key, at: physicalLooks[index].look.at)
      }
    }
    if owedEndLook != nil { owedEndLook = report.window == .unknown && report.resetsAt == nil ? merged : report }
    rewait(filling(merged, facts), facts: facts)
  }

  /// Waits on `newHit` instead, keeping the jitter and what Claude's stale notice said. Ask me holds typing at each tick
  /// (`isTypingHeld`), never through the owner: under it a typed owner stays one, as with no rewait (review-i9c P11b).
  private mutating func rewait(_ newHit: UsageLimitHit, facts: LimitWatchFacts) {
    guard newHit != hit else { return }
    let wasStale = schedule.pending?.claudeStale == true
    let isTypedOwnerKept = facts.policy == .ask && schedule.pending?.owner == .typedContinue
    hit = newHit
    schedule = schedule.waiting(
      for: newHit, capabilities: facts.capabilities, policy: isTypedOwnerKept ? .waitAndResume : facts.policy, jitterUnit: jitterUnit,
      at: facts.clock)
    if wasStale, schedule.pending?.owner == .claudeAutoContinue { schedule = schedule.claudeNoticed(.stale) }
  }

  /// The adopted wait yields to the relaunched pane's own limit: dropped, not resumed — its resumed resets stay (I14).
  private mutating func endAdoption() {
    adoption = nil
    schedule = schedule.cleared()
  }

  private mutating func endBlock(preserveExitEvidence: Bool) {
    if !preserveExitEvidence {
      // Ordinary working polls also reach this method. A turn that has not reported a limit
      // is still open when a later poll reads its first limit report.
      if exitEvidence.observedAt != nil { exitEvidence.openTurnID = nil }
      exitEvidence.observedAt = nil
      exitEvidence.sourceBlocked = false
    }
    adoption = nil
    blockID = nil
    ownerInputAt = nil
    hit = nil
    reported = nil
    isLimitTurnRunning = false
    limitTurns = []
    dismissal = nil
    notifiedLimit = nil
    isContinuedNoticeDue = false
    continued = nil
    continueOperation = nil
    lastShown = nil
    note = nil
    isHitNoticeDue = false
    isHandOffAsked = false
    handOffFailure = nil
  }

  /// The CLI's own report with what the status line (Claude, PF12) and usage (when on) know: the window
  /// the CLI did not name, a reset time it did not give — never in place of what it did (B1). Only a
  /// reset after the hit counts: an older one belongs to a window that is over.
  private func filling(_ hit: UsageLimitHit, _ facts: LimitWatchFacts) -> UsageLimitHit {
    let quota = facts.isUsageOn ? facts.quota.flatMap { $0.facts.freshness == .unknown ? nil : $0 } : nil
    var window = hit.window
    if window == .unknown {
      window = statusLine.fullWindow(after: hit.observedAt) ?? quota.flatMap(Self.fullWindow) ?? .unknown
    }
    let reset = Self.upcoming(hit.resetsAt, after: hit.observedAt)
      ?? Self.upcoming(statusLine.resetsAt(window), after: hit.observedAt)
      ?? Self.upcoming(quota.flatMap { Self.resetsAt(window, in: $0) }, after: hit.observedAt)
    return UsageLimitHit(subscription: hit.subscription, window: window, resetsAt: reset, observedAt: hit.observedAt)
  }

  // MARK: The banner

  private mutating func advance(_ facts: LimitWatchFacts, effects: inout LimitWatchEffects) {
    // An adopted wait (#86 I8) shows the limit it was, its hit as filled then, under the adoption's own facts.
    let facts = adoption?.facts(facts) ?? facts
    // The first owner input at this limit is kept: one is enough, and the carried wait doesn't change at each key (no save per key).
    if isWaiting, ownerInputAt == nil, let hit { ownerInputAt = facts.ownerInput(since: hit.observedAt) }
    if isWaiting, adoption == nil, let reported {
      let filled = filling(reported, facts)
      if filled != hit { rewait(filled, facts: facts) }
    }
    if isNewHit, isWaiting { effects.newLimitHit = hit }
    // The recorder runs with Codex typing off too: a natural hit is how Corc learns the real screen (CX5, D5). A failed turn looks at once. A limit a running turn reports
    // looks when that turn ends, clean or aborted: the first real hit's shape is unknown, and the CLI named a limit. That one costs no look if it resumed in this same drain.
    if let owed = owedFailureLook, isCodex {
      owedFailureLook = nil
      let sourceEventIndex = owedFailureEventIndex
      owedFailureEventIndex = nil
      let passiveID = owedFailurePassiveID
      owedFailurePassiveID = nil
      let failureTurn = owedFailureTurn
      owedFailureTurn = nil
      let look = SavedLook(key: UsageWindowKey(subscription: owed.subscription, window: owed.window, resetsAt: owed.resetsAt), at: facts.clock.wall)
      if let request = makeRecordingRequest(kind: .usageLimit, look: look, isFailure: true,
        at: facts.clock.wall, sourceEventIndex: sourceEventIndex, passiveBlockID: passiveID,
        failureTurn: failureTurn) {
        setRecordingRequest(request, effects: &effects)
      } else {
        // A clean-end look may still be pending for this physical limit. The
        // failure role gets another chance only when it naturally reports again.
        hasFailureLook = false
      }
    }
    if let owed = owedEndLook, (isWaiting || owedEndPassiveID != nil), isCodex, !isLimitTurnRunning {
      owedEndLook = nil
      let sourceEventIndex = owedEndEventIndex
      owedEndEventIndex = nil
      let passiveID = owedEndPassiveID
      owedEndPassiveID = nil
      let look = SavedLook(key: UsageWindowKey(subscription: owed.subscription, window: owed.window, resetsAt: owed.resetsAt), at: facts.clock.wall)
      if let request = makeRecordingRequest(kind: .usageLimit, look: look, isFailure: false,
        at: facts.clock.wall, sourceEventIndex: sourceEventIndex, passiveBlockID: passiveID) {
        setRecordingRequest(request, effects: &effects)
      }
    }
    if isContinuedNoticeDue, let hit, let continued {
      isContinuedNoticeDue = false
      effects.notices.append(
        LimitWatchText.continuedNotice(
          pane: pane, paneName: facts.paneName, hit: hit, at: continued.at, onItsOwn: false, text: facts.timeText))
    }
    switch shownBlock(facts.state) {
    case .lastTurnFailed: effects.banner = .show(LimitWatchText.lastTurnFailedBanner())
    case .contextFull, .none: effects.banner = .clear
    case .usageLimit:
      let banner = blockedBanner(facts, effects: &effects)
      if let dismissal {
        // Dismissed: quiet, unless the stale path started since — it asks the owner to act.
        guard lastShown?.response.banner.detail == .didNotContinue, !dismissal.wasStale else {
          effects.banner = .unchanged
          break
        }
        self.dismissal = nil
      }
      if let banner, adoption?.hidesExpiredAnnouncement(banner, at: facts.clock.wall) == true {
        effects.banner = .clear
      } else {
        effects.banner = banner.map { .show($0) } ?? .clear
      }
    }
    guard isHitNoticeDue, isWaiting, let hit, let lastShown else { return }
    guard hit.resetsAt != nil || facts.clock.wall >= hit.observedAt.addingTimeInterval(Self.noticeWait) else { return }
    isHitNoticeDue = false
    if let notifiedLimit, notifiedLimit.matches(hit) { return }
    notifiedLimit = NotifiedLimit(window: hit.window, resetsAt: hit.resetsAt)
    effects.notices.append(
      LimitWatchText.limitHitNotice(
        pane: pane, paneName: facts.paneName, hit: hit, response: lastShown.response, text: facts.timeText))
  }

  /// The failed turn the banner is about: an adopted wait's limit, though the relaunched pane shows none (#86 I8).
  private func shownBlock(_ state: AgentInputState) -> FailedTurnBanner {
    guard adoption != nil, let hit else { return FailedTurnBanner(state) }
    return .usageLimit(hit)
  }

  /// Follow only the newest episode for this account and window. An exact historical
  /// key still matches, but cannot move an older episode's drift cursor.
  private static func matchingRole(_ key: UsageWindowKey, in looks: inout [LookEpisode], at now: Date) -> Int? {
    let latest = looks.lastIndex { $0.look.key.subscription == key.subscription && $0.look.key.window == key.window }
    if let latest, looks[latest].look.followEstimate(key, at: now) { return latest }
    return looks.firstIndex { $0.look.matchesRecordedKey(key, at: now) }
  }

  private static func matchingPhysical(_ key: UsageWindowKey, in looks: inout [PhysicalEpisode], at now: Date) -> Int? {
    let latest = looks.lastIndex { $0.look.key.subscription == key.subscription && $0.look.key.window == key.window }
    if let latest, looks[latest].look.followEstimate(key, at: now) { return latest }
    return looks.firstIndex { $0.look.matchesRecordedKey(key, at: now) }
  }

  /// Make one slot without displacing the episode this report matched or a
  /// request whose delayed selection/save still has a callback to deliver.
  private static func roomForRole(_ looks: inout [LookEpisode], matched: Int?, pending: [UUID: PendingLook]) -> Bool {
    guard matched == nil, looks.count >= recordingHistoryLimit else { return true }
    let protected = Set(pending.values.compactMap(\.episodeID))
    guard let oldest = looks.firstIndex(where: { !protected.contains($0.id) }) else { return false }
    looks.remove(at: oldest)
    return true
  }

  private static func roomForPhysical(_ looks: inout [PhysicalEpisode], matched: Int?, pending: [UUID: PendingLook]) -> Bool {
    guard matched == nil, looks.count >= recordingHistoryLimit else { return true }
    let protected = Set(pending.values.compactMap(\.physicalID))
    guard let oldest = looks.firstIndex(where: { !protected.contains($0.id) }) else { return false }
    looks.remove(at: oldest)
    return true
  }

  /// Reserve an attempt, not the limit's saved key. A natural report is the only caller.
  private mutating func makeRecordingRequest(
    kind: CodexLimitCapture.Kind, look: SavedLook?, isFailure: Bool, at now: Date,
    sourceEventIndex: Int? = nil, passiveBlockID: UInt64? = nil,
    failureTurn: FailureTurnIdentity? = nil
  ) -> LimitScreenRecordingRequest? {
    let recordingBlockID = passiveBlockID ?? blockID
    guard let look else {
      guard recordingRequests.count < Self.recordingHistoryLimit else { return nil }
      guard !recordingRequests.values.contains(where: { $0.kind == kind }) else { return nil }
      let request = LimitScreenRecordingRequest(id: UUID(), kind: kind, needsVisibleFirstLook: false,
        source: isFailure ? .failedTurn : .cleanEnd, sourceEventIndex: sourceEventIndex)
      recordingRequests[request.id] = PendingLook(episodeID: nil, physicalID: nil, kind: kind,
        isFailure: isFailure, blockID: recordingBlockID, failureTurn: failureTurn)
      return request
    }
    var roles = isFailure ? failureLooks : endLooks
    var physical = physicalLooks
    let roleIndex = Self.matchingRole(look.key, in: &roles, at: now)
    let physicalIndex = Self.matchingPhysical(look.key, in: &physical, at: now)
    // A suppressed natural report still advances both cursors, including while the
    // first disk write is in flight. Neither cursor is advanced by its late callback.
    if isFailure { failureLooks = roles } else { endLooks = roles }
    physicalLooks = physical
    let visibleFile = physicalIndex.map { physical[$0].hasVisibleFile } ?? false
    let visiblePending = physicalIndex.map { physical[$0].visibleOwner != nil } ?? false
    let rolePending = roleIndex.map { index in recordingRequests.values.filter { $0.episodeID == roles[index].id } } ?? []
    let physicalPending = physicalIndex.map { index in recordingRequests.values.filter { $0.physicalID == physical[index].id } } ?? []
    // A natural report from another turn may try the visible screen while the
    // first request is still unresolved. Only a selected delayed screen reserves
    // this physical episode; provisional first rows cannot decide it.
    if rolePending.contains(where: { $0.blockID == recordingBlockID }) { return nil }
    if let roleIndex, roles[roleIndex].state == .visible { return nil }
    if visibleFile, !isFailure { return nil }
    if !visiblePending && !visibleFile && (rolePending + physicalPending).contains(where: { !$0.firstLookWasTaken || $0.selectedVisible }) { return nil }
    // Do this after dedup: a suppressed look must not evict old evidence. The
    // drift cursors above still follow a natural report even when there is no
    // room for a fresh request.
    guard recordingRequests.count < Self.recordingHistoryLimit,
      Self.roomForRole(&roles, matched: roleIndex, pending: recordingRequests),
      Self.roomForPhysical(&physical, matched: physicalIndex, pending: recordingRequests)
    else { return nil }
    // A selected but unsaved older screen may fail on disk. A later failure
    // keeps its own visible candidate until that outcome is known.
    let linesOnly = visibleFile && isFailure
    let needsVisibleFirstLook = (physicalIndex.map { physical[$0].hasFile } ?? false) || !physicalPending.isEmpty
    let request = LimitScreenRecordingRequest(id: UUID(), kind: kind, needsVisibleFirstLook: needsVisibleFirstLook,
      source: isFailure ? .failedTurn : .cleanEnd, sourceEventIndex: sourceEventIndex,
      linesOnly: linesOnly, preserveMetadata: isFailure && !physicalPending.isEmpty)
    let episodeID: UUID
    if let roleIndex {
      episodeID = roles[roleIndex].id
      if !linesOnly { roles[roleIndex].state = .pending }
    } else {
      episodeID = UUID()
      roles.append(LookEpisode(id: episodeID, look: look, blockID: recordingBlockID, state: .pending))
    }
    let physicalID: UUID
    if let physicalIndex {
      physicalID = physical[physicalIndex].id
    } else {
      physicalID = UUID()
      physical.append(PhysicalEpisode(id: physicalID, look: look, blockID: recordingBlockID,
        hasFile: false))
    }
    if isFailure { failureLooks = roles } else { endLooks = roles }
    physicalLooks = physical
    recordingRequests[request.id] = PendingLook(episodeID: episodeID, physicalID: physicalID,
      kind: kind, isFailure: isFailure, blockID: recordingBlockID, failureTurn: failureTurn)
    return request
  }

  /// An update carries one recorder effect. If a later natural event in the same drain wins,
  /// its replaced request must not remain in flight in this watch.
  private mutating func setRecordingRequest(_ request: LimitScreenRecordingRequest, effects: inout LimitWatchEffects) {
    if let previous = effects.recordLimitScreen {
      self = notingRecordingOutcome(previous, savedName: nil, hasRows: false)
    }
    effects.recordLimitScreen = request
  }

  /// While the pane is limit-blocked: the wait's decision, or after a resume the "continued" note.
  private mutating func blockedBanner(_ facts: LimitWatchFacts, effects: inout LimitWatchEffects) -> PaneAutomationBanner? {
    guard isWaiting, let hit else {
      if let continued {
        guard !continued.byOwner else { return nil }
        let subject = lastShown?.response.banner.subject ?? subscription.provider.rawValue.capitalized
        return LimitWatchText.continuedBanner(
          subject: subject, at: continued.at, onItsOwn: continued.onItsOwn, text: facts.timeText)
      }
      return lastShown.map { LimitWatchText.banner($0, text: facts.timeText, note: note) }
    }
    resolveWakeRead(hit, facts)
    // After a relaunch the time Corc was down counts as the pane wait (#86 I8): past it the owner resumes, in today's words.
    if adoption?.hasRunOut(schedule.pending, capabilities: facts.capabilities, now: facts.clock.wall) == true, !isLeftToOwner {
      isLeftToOwner = true
      note = .continueGaveUp(facts.continueResume)
    }
    // While a wake's reading is owed, or after it never came, the schedule may not type (MF3).
    let isTypingHeld = wokeAt != nil || isLeftToOwner || isResetNotTheCLIs || facts.policy == .ask
    let capabilities = isTypingHeld ? Self.bannerOnly(facts.capabilities) : facts.capabilities
    let due = schedule.pending?.continueDue
    var (next, step) = schedule.tick(
      at: facts.clock, quota: facts.quota, capabilities: capabilities, isPaneReady: facts.continueHold == nil)
    if step == .recheckFirst {
      next = next.rechecked()
      // After a sleep or a clock jump only a typed "continue" waits on usage: ask for a reading, and type
      // nothing until one taken since shows room (`resolveWakeRead`, review-f4 B2).
      if next.pending?.owner == .typedContinue {
        effects.refreshUsage = true
        wokeAt = facts.clock.wall
      }
    }
    schedule = next
    let shown = Self.sayingResetPassed(decide(step, hit: hit, facts: facts, effects: &effects), now: facts.clock.wall)
    if effects.typeContinue { effects.continueDue = due }
    lastShown = shown
    return LimitWatchText.banner(shown, text: facts.timeText, note: note)
  }

  private mutating func decide(
    _ step: ResumeStep, hit: UsageLimitHit, facts: LimitWatchFacts, effects: inout LimitWatchEffects
  ) -> LimitShown {
    let responder = LimitResponder(policy: facts.policy)
    // The pane's wait ended, either way (CX5).
    if note?.isAboutTheWait == true { note = nil }
    if step == .paneNeverReady {
      isLeftToOwner = true
      note = facts.continueHold == .goalPausedByOwner ? .goalPausedByOwner : .continueGaveUp(facts.continueResume)
    }
    // A reset resumed once (I14), or a wake whose reading never came, or a pane that never could take it, or a reset the CLI didn't report: the owner
    // resumes — the banner says when it resets, never "Resumes" (review-f4 MF1, MF3).
    let key = UsageWindowKey(subscription: hit.subscription, window: hit.window, resetsAt: hit.resetsAt)
    let spent = spentReceipts.contains { $0.isSameWindow(as: key) || $0.isSameUnlabelledCodexReset(as: key) }
      || schedule.resumed.contains { $0.isSameUnlabelledCodexReset(as: key) }
    let isBannerOnly = spent || step == .resumed || isLeftToOwner || isResetNotTheCLIs
    let situation = LimitSituation(
      accounts: facts.accounts, target: facts.target,
      capabilities: isBannerOnly ? Self.bannerOnly(facts.capabilities) : facts.capabilities,
      lastClaudeNotice: schedule.lastClaudeNotice, isUsageOn: facts.isUsageOn, automaticMove: facts.automaticMove)
    if let handOffFailure {
      let fallBack = responder.fallBack(to: hit, in: situation, handoffFailure: handOffFailure)
      return LimitShown(fallBack, note: .handOffFailed(why: handOffFailure))
    }
    switch step {
    case .focusPane:
      return LimitShown(responder.claudeDidNotContinue(after: hit, in: situation))
    case .expectClaudeContinue(until: .none):
      // The reset the CLI named passed before this hit (a resumed turn failed on the window that just
      // reset): 5 minutes after it with no resume is the stale path, as for any reset (§3.10).
      if let reportedReset, facts.clock.wall >= reportedReset.addingTimeInterval(schedule.timing.claudeContinueGrace) {
        return LimitShown(responder.claudeDidNotContinue(after: hit, in: situation))
      }
    case .typeContinue:
      // A1's one exception, Codex only: never Claude, never with either switch off, never under Ask me.
      if subscription.provider == .codex, facts.capabilities.mayTypeCodexContinue, facts.policy != .ask {
        // The schedule has ended this wait at the usual due tick. Deny a duplicate here so it
        // cannot leave a live wait that later starts an unrelated automatic handoff.
        resumedAt = facts.clock.wall
        guard !spent else { break }
        effects.typeContinue = true
        let operation = UUID()
        continueOperation = operation
        effects.continueOperation = operation
        effects.continueResume = facts.continueResume
        effects.continueRelaunchedLimit = relaunchedLimit
        typedResume = facts.continueResume
        note = .typingContinue(facts.continueResume)
      }
    case .waitForPane:
      note = facts.continueHold.map { LimitPaneNote($0, typing: facts.continueResume) }
    case .idle, .waitUntil, .recheckFirst, .waitForUsage, .paneNeverReady, .expectClaudeContinue, .limitScreen, .leftToOwner, .resumed:
      break
    }
    let response = responder.respond(to: hit, in: situation)
    guard case .handOff(let target, _) = response.action else { return notingNoTarget(response, facts: facts) }
    guard facts.canHandOffAutomatically else {
      // No failover is running: no handoff started, so none "didn't finish" (review-f4 B11).
      let waiting = LimitResponder(policy: .waitAndResume).respond(to: hit, in: situation)
      let banner = LimitBanner(
        subject: waiting.banner.subject, window: waiting.banner.window, detail: waiting.banner.detail,
        note: LimitWatchText.automaticHandOffUnavailable)
      let unavailable = LimitResponse(action: waiting.action, banner: banner, buttons: waiting.buttons)
      return LimitShown(unavailable, note: .automaticHandOffUnavailable)
    }
    if !isHandOffAsked {
      isHandOffAsked = true
      effects.handOff = target
    }
    return LimitShown(response)
  }

  /// A limit with no account to take the session. Every other account out for lack of room: any policy says "No other
  /// account has room for a Hand Off now." (Chase 11-11, CT-269). Otherwise only Keep working says why, account by
  /// account (lane-f5m default, pending Chase).
  private func notingNoTarget(_ response: LimitResponse, facts: LimitWatchFacts) -> LimitShown {
    guard facts.target.target == nil, response.banner.note == nil else {
      return LimitShown(response, note: Self.refusal(response, facts.automaticMove))
    }
    let noRoom = FailoverTargets.noRoomWhy(choice: facts.target, from: subscription, accounts: facts.accounts)
    guard noRoom != nil || facts.policy == .keepWorking else {
      return LimitShown(response, note: Self.refusal(response, facts.automaticMove))
    }
    let why =
      noRoom
      ?? FailoverTargets.whyNone(
        choice: facts.target, from: subscription, accounts: facts.accounts,
        codexWritesEnabled: facts.capabilities.codexWritesEnabled)
    let banner = LimitBanner(
      subject: response.banner.subject, window: response.banner.window, detail: response.banner.detail, note: why)
    let noTarget = LimitResponse(action: response.action, banner: banner, buttons: response.buttons)
    return LimitShown(noTarget, note: noRoom == nil ? .noTarget(why: why) : .noRoom(why: why))
  }

  // MARK: After a wake (MF3)

  /// A Codex wait that saw a wake or a clock jump types again only once an exact usage reading taken
  /// since shows room in the limited window. With usage off, or with no such reading within
  /// `wakeReadWait` of the "continue" being due, the owner resumes (banner only).
  private mutating func resolveWakeRead(_ hit: UsageLimitHit, _ facts: LimitWatchFacts) {
    guard let wokeAt else { return }
    if facts.isUsageOn, Self.showsRoom(facts.quota, in: hit.window, readSince: wokeAt) {
      self.wokeAt = nil
      return
    }
    let due = Self.upcoming(hit.resetsAt, after: hit.observedAt).map { $0.addingTimeInterval(schedule.pending?.jitter ?? 0) }
    let giveUpAt = max(wokeAt, due ?? wokeAt).addingTimeInterval(Self.wakeReadWait)
    guard !facts.isUsageOn || facts.clock.wall >= giveUpAt else { return }
    self.wokeAt = nil
    isLeftToOwner = true
  }
}
