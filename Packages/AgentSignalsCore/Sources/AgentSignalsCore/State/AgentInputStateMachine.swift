import Foundation
import SessionAllocation

/// Folds one agent generation's signals into its input state and answers "may Corc type here
/// now?" (§3.4, risk R1, I9, I18, I25, I30, I31, S1 #7). A positive rule: a write is allowed only
/// after a clean turn end or (Claude only) a fresh session start with nothing since — never because
/// the output went quiet. A value type: every `applying…` / `recording…` / `noting…` call returns the
/// next machine.
public struct AgentInputStateMachine: Sendable, Equatable {
  /// Output must be quiet this long before a paste (§3.4 rule 4).
  public static let quietOutputSeconds: TimeInterval = 1.0
  /// How many recent signals the machine keeps for `EnterGuard` and `PromptRecordCheck`.
  public static let recentSignalLimit = 64
  /// How long a Codex turn end must stand before Corc types (or retires the CLI) after it. With a
  /// goal active, Codex started its next turn on its own 7 ms after `task_complete`, and the screen
  /// went busy 19 ms after it (C0b2 R5, G1 → G2): 0.5 s is about 70 times that gap, and adds next to
  /// nothing to a write, which the quiet-output rule already holds about as long after a turn end (the
  /// screen goes idle 0.01–0.33 s before `task_complete`, R1).
  public static let codexTurnSettleSeconds: TimeInterval = 0.5
  /// Claude `SessionEnd.reason` of `/clear`: the CLI goes on, with a new session.
  static let claudeClearReason = "clear"
  /// How long a teammate's report may be due with no record of the turn it starts, after the later of what said it
  /// is due and the pane's newest main-chain signal (review-cl5d S5). Live, that record lands 0.26–0.46 s after a
  /// teammate's `TeammateIdle` and 0.46 s after its message to the lead (V1o F6): 15 s is about 30 times that.
  public static let reportWaitSeconds: TimeInterval = 15
  /// The recipients of a teammate's `SendMessage` that always reach the lead: Claude names the lead `team-lead` to
  /// its teammates (V1o F6: its message starts a lead turn with no hook), `main` (queued with a `UserPromptSubmit`),
  /// and `*` (everyone). Any other recipient reaches the lead too unless it names an agent of this session
  /// (`reachesTheLead`, review-cl5d SHOULD-3b), and so does one Corc can't read (fail closed).
  static let leadRecipients: Set<String> = ["team-lead", "main", "*"]
  /// How many agent names the machine keeps (`knownAgentNames`); a name past it is unknown, so a message to it holds.
  static let knownAgentNameLimit = 32
  /// After a key at a Codex overlay, how long until the screen alone may say the overlay still shows, when no new frame came. That
  /// key may have closed it, and the next one then goes to the input box while the view still draws the overlay (CX3, measured on
  /// 0.164: `y` + `Z` at once leaves `Z` in the box). Codex draws within 2 ms of any key, a key that does nothing too (`noop-x`:
  /// 1.7 ms): a frame says it almost at once. This is for a frame that never comes; a second is about 500 times that.
  public static let dialogKeySettleSeconds: TimeInterval = 1

  /// The account this generation runs on: a limit block names it.
  public let subscription: Subscription
  public let generation: UInt64
  private var phase: Phase = .notStarted
  /// The stamp of the phase-setting signal applied last. A release (a phase becoming ready) stamped
  /// before it is refused; a hold always applies (delta A).
  private var phaseAt: Date?
  /// The newest prompt submission: Claude `UserPromptSubmit`; Codex, a rollout user message (Codex
  /// has no hook). A Claude transcript record never counts: an interrupt or a local command writes one too.
  /// Nor does a turn Claude started on its own (`automaticPrompt`, V1h V2): no one submitted it.
  public private(set) var lastPromptSubmittedAt: Date?
  /// The submission applied last, with the user's Enter it consumed, if any (the owner's prompt proof,
  /// I1b; §16 "Prompt origin").
  public private(set) var lastSubmission: PromptSubmission?
  /// Corc last wrote into this pane (`notingAutomationWrite`): a Codex prompt recorded after it, with no Enter of the owner's, is Corc's turn (CX8d).
  private var lastAutomationWriteAt: Date?
  /// The newest key, paste, drop or Enter from the user in this pane (A10: not focus, mouse or query bytes).
  public private(set) var lastUserInputAt: Date?
  /// The newest such input made while no permission prompt or elicitation dialog showed: what a running
  /// rotation's predecessor may not get (A9). Answering the agent's own dialog is not that (review-f3 M4),
  /// but a key after the answering Enter is, though no hook line has ended the dialog yet (review-f3 N1).
  public private(set) var lastPromptInputAt: Date?
  /// The dialog showing now had its answering Enter: the CLI went back to work, and the keys go to the
  /// prompt again. A new dialog needs its own answer.
  private var isDialogAnswered = false
  /// What the user may have left in the prompt (`DraftTracker`).
  private var drafts = DraftTracker()
  /// A Codex pane: the phase a dialog its screen showed covers, and comes back to when the dialog goes. Its own records may move
  /// the phase on meanwhile, as a sub-agent's overlay shows while the main thread's turn ends: this then says nothing, and the next
  /// look that reads the overlay puts the dialog over the new phase.
  private var phaseUnderDialog: Phase?
  /// A Codex pane: the newest key that went to an overlay, and the view's frames at its look.
  private var lastDialogKey: DialogKey?
  /// A Codex pane: the owner typed into a form that still shows. The form takes that text with it when it closes.
  private var hasFormText = false
  /// Looks in a row that found no overlay while `hasFormText` stood. In a resize the terminal takes its new width before Codex's redraw,
  /// and a look in between reads none (replayed, `cx3-mix`); the text goes at the second look (review-cx3 L1).
  private var formGoneLooks = 0
  /// The newest clean turn end of this generation.
  public private(set) var lastCleanTurnEndAt: Date?
  /// The failed turn that blocks every write (A1, I31), if any.
  public private(set) var block: TurnBlock?
  public private(set) var lastAutoResumeNotice: ClaudeAutoResumeNotice?
  public private(set) var recentSignals: [AgentSignal] = []
  /// Any prompt, turn, tool or compaction seen: after one, `SessionStart(resume)` is no longer fresh.
  private var hasTurnActivity = false
  /// Whether this generation has had a prompt, a turn, a tool call or a compaction since its session started
  /// (lane-proc R2b). False only for a session that stands before its first prompt: its start line came — so
  /// its hooks write here — and none of those since. Whatever its CLI's tree holds then, the CLI started for
  /// itself at launch (its MCP and plugin servers), never the agent. nil before the start line: nothing can
  /// be said yet (in the headed pass of 2026-10-11 that line came 23 s in, once the folder trust dialog was
  /// answered). True in every other case, also one this can't tell (a start that is not fresh, an ended
  /// session): the caller must take that as "the agent may have run something". True for good, too, once a
  /// signal came that Corc could not read (`hasHadUnrecognizedSignal`): the line it may have missed could
  /// be the first prompt (review-proc A1).
  public var turnActivitySinceStart: Bool? {
    if hasTurnActivity || hasHadUnrecognizedSignal { return true }
    switch phase {
    case .notStarted: return nil
    case .ready: return false
    default: return true
    }
  }
  /// When the turn now open started — its first prompt, `task_started`, tool or auto-continue; nil
  /// between turns. A usage limit reported after it is that turn's own (review-cxw M2).
  private var openTurnStartedAt: Date?
  /// Each turn of this generation, from that start to its end (lane-mark6 item 1): what the CLI starts outside them is its own, never the agent's work. They name this pane's CLI,
  /// whose margin the scan gives them (lane-mark7 item 1).
  public private(set) var turnWindows: AgentTurnWindows
  /// That start's place in `arrivals`: a Codex limit is the ending turn's own when it came after it.
  private var openTurnStartArrival: UInt64?
  /// How many signals this generation applied: the order Codex wrote them in, since its rollout is one
  /// file read in order (lane-cx5 residual: two records can share a millisecond stamp).
  private var arrivals: UInt64 = 0
  /// The arrival of the usage-limit report applied last.
  private var lastLimitArrival: UInt64?
  /// The Codex turns open now, oldest first, by `turn_id` (review-cxw S1, R1): `task_started` opens one;
  /// its `task_complete` or `turn_aborted` closes it. The pane is idle only when none is open.
  private var openCodexTurns: [OpenCodexTurn] = []
  /// When the open Claude turn started, if Claude started it on its own — a background task finished (V1h
  /// V2), a cron fired, it auto-continued (V1j delta 1) — or when a notification came into it (V1j delta 2):
  /// Claude works in it on its own. nil while no such turn is open.
  private var automaticTurnStartedAt: Date?
  /// The Claude sub-agents and in-process teammates of this pane, from their own hook lines (review-install
  /// MUST-1): alive, and whether a permission prompt of theirs shows. Never part of the pane's phase.
  public private(set) var subAgents = SubAgentWatch()
  /// What the newest clean Claude turn end listed: teammates, background sub-agents, scheduled tasks.
  private var listedDependents = SessionDependents.none
  /// A teammate's report is due: a lead turn Claude starts with no hook may come any moment (cl5a, review-cl5d M3).
  /// nil while none is due.
  private var reportDue: ReportDue?
  /// The newest record of a lead turn a teammate started (`teammateTurnRecorded`): a trigger read after it may be
  /// its own, read late.
  private var lastTeammateTurnAt: Date?
  /// The names this session's agents go by, from their own hook lines (`agent_type`: a teammate's is the name it was
  /// spawned with, V1o): a `SendMessage` to one of them goes to that agent, not to the lead.
  private var knownAgentNames: Set<String> = []
  /// The newest signal of the pane's own main chain (not an idle or sign-in notice): the report hold's bound runs
  /// from it, so a lead that still works or just ended a turn is never read as one no record will come for.
  private var lastMainChainSignalAt: Date?
  /// The pane's own tool calls with a `PreToolUse` and no `PostToolUse` yet, in the turn that runs now. Only
  /// while one is pending can a prompt notice be the pane's own (`applyDialogNotice`).
  private var pendingOwnTools = 0
  private var unrecognized: Unrecognized? {
    didSet { if unrecognized != nil { hasHadUnrecognizedSignal = true } }
  }
  /// A signal Corc could not read came in this generation: a skipped oversized spool line, a spool cut
  /// short or replaced, hook data it could not read, lost output. `unrecognized` clears at the next clean turn
  /// end or fresh start; this never does. A line may have been missed, so "nothing has happened yet" can no
  /// longer be said (`turnActivitySinceStart`).
  private var hasHadUnrecognizedSignal = false
  private var breaker: Breaker?
  /// Corc's own write, left in a Codex pane's box with no Enter (CX8g): only the owner's Enter, or a settled look at an empty box, ends it. Nothing is typed on top of it.
  private var writeLeftInBox: WriteLeftInBox?
  /// What the pane's rollout says of its Codex sub-agents (M3): `AgentPaneSignals` keeps this up to date from its thread watch.
  private var codexSubAgents = CodexSubAgentLiveness.none
  /// What a rotation would end of them (CX8).
  private var codexSubAgentDependents = SessionDependents.none
  /// The newest record in the main rollout, change in a sub-agent's file or wake from sleep, by the pane's clock; the launch before any (`CodexSubAgentDoubt`).
  private var codexActivityAt: Date?

  private enum Phase: Sendable, Equatable {
    case notStarted
    /// A clean turn end (with its details) or a fresh session start.
    case ready(since: Date, turnEnd: TurnEnd?)
    case working(since: Date)
    case dialog(since: Date, isPermission: Bool)
    case compacting(since: Date)
    case compacted(since: Date)
    /// A `SessionStart` that is not fresh (`clear`, a `resume` after turns).
    case restarted(since: Date)
    /// The turn ended on an error; `block` says which.
    case failed(since: Date)
    /// Codex `turn_aborted` closed the last open turn: interrupted, no turn end.
    case interrupted(since: Date)
    case exited
  }

  private struct OpenCodexTurn: Sendable, Equatable {
    let id: String
    let startedAt: Date
    /// Its `task_started`'s place in `arrivals`.
    let arrival: UInt64
    /// It recorded a user prompt: a user's own turn, which Codex starts only when idle (C0b-2).
    var hasPrompt = false
  }

  private struct DialogKey: Sendable, Equatable {
    let at: Date
    let framesTaken: UInt64?
  }

  private struct Breaker: Sendable, Equatable {
    let openedAt: Date
    let reason: String
  }

  private struct WriteLeftInBox: Sendable, Equatable {
    let kind: WriteKind
    let at: Date
  }

  private struct Unrecognized: Sendable, Equatable {
    let at: Date
    let reason: String
  }

  /// What said a teammate's report is due, and the record of the lead turn it started, once read.
  private struct ReportDue: Sendable, Equatable {
    /// The newest line that said so: a teammate's `TeammateIdle`, an agent's `SubagentStop`, or its message to the
    /// lead.
    let since: Date
    /// The record of the turn it started (`teammateTurnRecorded`), stamped at or after `since`; nil while none
    /// was read.
    var recordedAt: Date?
  }

  public init(subscription: Subscription, generation: UInt64) {
    self.subscription = subscription
    self.generation = generation
    self.turnWindows = AgentTurnWindows(provider: subscription.provider)
  }

  public var provider: Provider { subscription.provider }

  // MARK: Folding

  /// Applies one signal. A signal of another generation changes nothing (I3). A failure or limit
  /// report older than the last clean turn end belongs to a failure that is over (a transcript can be
  /// read after the hooks), so it changes nothing either.
  public func applying(_ signal: AgentSignal) -> AgentInputStateMachine {
    applying(signal, holdsEnter: false)
  }

  /// `holdsEnter`: a Claude `UserPromptSubmit` whose Enter waits for its transcript record to say who
  /// started its turn (V1j delta 1, `AgentPaneSignals`): the Enter it would take is held for it, not taken,
  /// and no submission is applied until `endingEnterHold(of:isTaken:)`. Everything else applies as always.
  func applying(_ signal: AgentSignal, holdsEnter: Bool) -> AgentInputStateMachine {
    guard signal.generation == generation else { return self }
    if case .subAgent(let subAgent) = signal.kind {
      return applyingSubAgent(subAgent, at: signal.at, windowAt: signal.windowAt, isBorn: signal.bornAt != nil, toolUseID: signal.toolUseID)
    }
    if Self.isFailureReport(signal.kind), let end = lastCleanTurnEndAt, signal.at < end { return self }
    var next = self
    // The machine holds 64 signals and the ready turn end for as long as the pane lives; a whole Codex reply
    // (up to 4 MB) stays only in the rotation's turn history, which the capture reads.
    let signal = signal.holdingBoundedReply()
    next.recentSignals = Array((recentSignals + [signal]).suffix(Self.recentSignalLimit))
    next.arrivals += 1
    let at = signal.at
    if !Self.saysNothingOfTheMainChain(signal.kind) { next.lastMainChainSignalAt = max(at, lastMainChainSignalAt ?? at) }
    switch signal.kind {
    case .sessionStarted(let source):
      next.applyStart(source, at: at)
    case .promptSubmitted:
      next.lastPromptSubmittedAt = max(at, lastPromptSubmittedAt ?? at)
      if holdsEnter {
        next.drafts.hold(forSubmissionAt: at)
      } else {
        next.noteSubmission(PromptSubmission(at: at, userEnterAt: next.drafts.submission(at: at)))
      }
      next.automaticTurnStartedAt = nil
      next.pendingOwnTools = 0
      next.setPhase(.working(since: at), at: at)
    case .midTurnPrompt(_, _, let isAutomatic):
      // Folded into the running turn (V1i N(b), V1j delta 2): no turn starts, and the turn it joined stays
      // what it was — a background task's notification only adds Claude's own work to it.
      if isAutomatic {
        next.automaticTurnStartedAt = automaticTurnStartedAt ?? at
      } else {
        next.lastPromptSubmittedAt = max(at, lastPromptSubmittedAt ?? at)
        next.lastSubmission = PromptSubmission(at: at, userEnterAt: next.drafts.submission(at: at))
      }
      if !isTurnPhase { next.setPhase(.working(since: at), at: at) }
    case .automaticPrompt:
      // A background task's completion (V1h V2): the turn is work, but no one submitted it. It moves no
      // prompt time and takes no Enter, so it can never prove a prompt the owner's (review-i1b B13).
      next.automaticTurnStartedAt = at
      next.setPhase(.working(since: at), at: at)
    case .automaticPromptRecorded:
      next.applyAutomaticRecord(at: at)
    case .teammateTurnRecorded:
      next.applyTeammateTurnRecord(at: at)
    case .promptAbsorbed:
      break  // its own `UserPromptSubmit` was applied, and the turn it joined runs on to one `Stop`
    case .promptRecorded:
      if provider == .codex {
        next.lastPromptSubmittedAt = max(at, lastPromptSubmittedAt ?? at)
        next.lastSubmission = PromptSubmission(at: at, userEnterAt: next.drafts.submission(at: at))
        // Whatever was in the box went with this prompt (CX8g).
        if let left = writeLeftInBox, at >= left.at { next.writeLeftInBox = nil }
        // A rollout user message is always inside a turn — a new one or a steer (C0b-2) — so it holds
        // like `task_started`, even if that record was never read.
        next.setPhase(.working(since: workingSince ?? at), at: at)
      }
    case .goalCommand:
      // The owner's Codex `/goal` took its Enter, just before it (C0b3 G1): no draft is left.
      next.drafts.commandTaken(at: at)
    case .turnStarted, .toolStarted, .toolFinished:
      if case .toolStarted = signal.kind { next.pendingOwnTools += 1 }
      if case .toolFinished = signal.kind { next.pendingOwnTools = max(0, pendingOwnTools - 1) }
      next.setPhase(.working(since: workingSince ?? at), at: at)
    case .permissionRequested:
      next.drafts.dialogShown(at: at)
      next.setPhase(.dialog(since: at, isPermission: true), at: at)
    case .notice(let notice):
      next.applyNotice(notice, at: at)
    case .screenDialogShown(let isPermission):
      next.enterScreenDialog(isPermission: isPermission, at: at)
    case .screenDialogGone:
      next.leaveScreenDialog(at: at)
    case .compactionStarted:
      next.setPhase(.compacting(since: at), at: at)
    case .compactionFinished:
      next.setPhase(.compacted(since: at), at: at)
    case .turnAborted(let turnID):
      next.closeAbortedTurn(turnID, at: at)
    case .turnEnded(let end):
      next.applyTurnEnd(end, at: at, windowAt: signal.windowAt, isBorn: signal.bornAt != nil)
    case .turnFailed(let failure):
      // An older turn's failure read late — its transcript record after the next turn's line (review-cl3b
      // LOW-1) — blocks writes, but the turn that runs now runs on (`trackOpenTurn`). A failed turn's end is a
      // turn end to Claude's queue too: it ran a prompt queued during the turn 12 ms after it (V1l z2), so an
      // Enter typed during the turn has its match window from here, as at a clean end.
      if !isEarlierTurnsFailure(at: at) {
        next.setPhase(.failed(since: at), at: at)
        if provider == .claude { next.drafts.turnEnded(at: at) }
        next.subAgents.endPermissionRequests(through: at)
        next.endReport(turnEndedAt: at, turnStartedAt: openTurnStartedAt)
      }
      next.addBlock(failure, at: at)
    case .limitReported(let hit):
      next.addBlock(TurnFailure(error: "usage_limit", kind: .usageLimit(hit)), at: at)
      // A Codex token count comes only inside a turn (C0b, C0b2, C0b3: never at a launch). One before any
      // turn was seen is a turn whose start Corc missed — a resume's goal turn — so it runs until
      // its end: never a safe point mid-turn (C0b3 delta 2, the `.limitBlocked` hole).
      if provider == .codex, phase == .notStarted { next.setPhase(.working(since: at), at: at) }
    case .sessionEnded(let reason):
      // `/clear` ends the session and starts a new one 56 ms later in the same CLI (V1h delta 6): the pane
      // restarted, it never exited — a drain between the two must not read "ended" anywhere.
      next.setPhase(provider == .claude && reason == Self.claudeClearReason ? .restarted(since: at) : .exited, at: at)
      next.subAgents.endAllPermissionRequests()
      next.reportDue = nil
    case .unrecognized(let reason):
      next.unrecognized = Unrecognized(at: at, reason: reason)
    case .subAgent:
      break  // applied above: never part of the pane's own turn
    }
    if Self.isTurnActivity(signal.kind) { next.hasTurnActivity = true }
    next.trackOpenTurn(signal.kind, at: at, windowAt: signal.windowAt, isBorn: signal.bornAt != nil, toolUseID: signal.toolUseID)
    return next
  }

  /// A hook line of a Claude sub-agent or in-process teammate (review-install MUST-1): noted in `subAgents`,
  /// and nothing of the pane's own turn changes — no phase, no block, no open turn, no turn activity, no
  /// recent signal (a busy teammate would push the pane's own out, and stop every paste's Enter). Its failure
  /// is its own: a sub-agent that overflows its window fails one tool call, not the session. One thing of
  /// it reaches the pane's keys: its permission prompt shows in this pane, so it holds writes as the pane's
  /// own prompt does (`lifecycleHolds`), and an Enter typed then answers it.
  ///
  /// One more: a teammate that went idle or stopped, or sent the lead a message, makes Claude start a lead turn
  /// with no hook at all, a fraction of a second later (V1o F6) — a write then lands in that turn. So from that
  /// line a teammate's report is due (`teammateReportDue`), in any phase, until the turn it starts has shown and
  /// ended, or its bound passes with no record of it (`endingReportWait`).
  ///
  /// Its tool calls are kept beside the pane's turns (lane-mark8 item 2): what is born in one is the agent's work, whether or not the lead's turn runs. `windowAt`: when its hook
  /// run was born (`AgentSignal.windowAt`); `toolUseID`: the call its line is of, which pairs its two lines (lane-mark9 item 1).
  private func applyingSubAgent(_ signal: SubAgentSignal, at: Date, windowAt: Date, isBorn: Bool, toolUseID: String?) -> AgentInputStateMachine {
    guard provider == .claude, phase != .exited else { return self }
    var next = self
    next.subAgents.note(signal, at: at)
    switch signal.event {
    case .toolStarted: next.turnWindows = turnWindows.startingAgentToolCall(signal.agentID, toolUseID, at: windowAt)
    case .toolFinished, .messageSent: next.turnWindows = turnWindows.endingAgentToolCall(signal.agentID, toolUseID, at: windowAt, isBorn: isBorn)
    case .wentIdle, .stopped: next.turnWindows = turnWindows.endingAgentToolCalls(of: signal.agentID, at: windowAt)
    case .permissionRequested, .failed: break
    }
    if let name = signal.agentType, !name.isEmpty, knownAgentNames.count < Self.knownAgentNameLimit {
      next.knownAgentNames.insert(name)
    }
    switch signal.event {
    case .permissionRequested:
      next.drafts.dialogShown(at: at)
      next.isDialogAnswered = false
    case .wentIdle, .stopped:
      next.noteReportDue(at: at)
    case .messageSent(let recipient):
      if Self.reachesTheLead(recipient, knownAgents: knownAgentNames) { next.noteReportDue(at: at) }
    case .toolStarted, .toolFinished, .failed:
      break
    }
    return next
  }

  /// A teammate's `SendMessage` to `recipient` reaches the lead: `leadRecipients`, the lead by its team address
  /// (`team-lead@…`), no recipient read, or any name that is none of this session's agents (`knownAgents`) — a lead a
  /// custom team config named otherwise, a spelling Corc has not seen (review-cl5d SHOULD-3b). Only a message to
  /// an agent seen by its own lines holds nothing; one sent before that agent's first line holds, fail closed.
  static func reachesTheLead(_ recipient: String?, knownAgents: Set<String>) -> Bool {
    guard let recipient else { return true }
    if leadRecipients.contains(recipient) || recipient.hasPrefix("team-lead@") { return true }
    return !knownAgents.contains(recipient)
  }

  /// A line at `at` says a teammate's report is due. A record of its turn already read at or after it is that
  /// report's, read first: a turn end already applied after that record means the report came and went.
  private mutating func noteReportDue(at: Date) {
    let since = max(at, reportDue?.since ?? at)
    let recorded = lastTeammateTurnAt.flatMap { $0 >= since ? $0 : nil }
    if let recorded, lastCleanTurnEndAt.map({ $0 >= recorded }) ?? false {
      reportDue = nil
      return
    }
    reportDue = ReportDue(since: since, recordedAt: recorded)
  }

  /// A turn that started at `startedAt` ended — cleanly or on an error — at `at`. A due report is over when that turn
  /// was its own: its record was read (the idle notice, a message to `team-lead`), or the turn began at or after the
  /// line that said the report was due — a sub-agent's hand-back or a message to `main` comes as a
  /// `UserPromptSubmit` and a turn of its own, and frees writes at its end, not 15 s later (review-cl5d SHOULD-1). In
  /// a session with a teammate, a notice queued behind such a turn still holds: that turn's `Stop` waits 10 s, and
  /// the notice's record, with the running prompt's id, makes it go on (`ClaudeStopConfirmation`).
  private mutating func endReport(turnEndedAt at: Date, turnStartedAt startedAt: Date?) {
    guard let due = reportDue, at >= due.since else { return }
    let isAnswered = due.recordedAt.map { at >= $0 } ?? false
    let startedSince = startedAt.map { $0 >= due.since } ?? false
    guard isAnswered || startedSince else { return }
    reportDue = nil
  }

  /// The record of a lead turn a teammate started (`teammateTurnRecorded`), stamped `at` (V1n delta 5, V1o F6). It
  /// may be read late — after that turn's `Stop`, or the owner's next prompt — so it opens the turn only when
  /// nothing since its time ended or replaced it, as a completion turn's record does (`applyAutomaticRecord`). It is
  /// no background task's turn (`automaticTurnStartedAt` stays as it is): the rotation's look reads it as the
  /// session's own work, `turnRunning`, as it did when this record read as a prompt. A report due since before it
  /// is this one's: its turn's end ends it — at once, when that end was applied first.
  private mutating func applyTeammateTurnRecord(at: Date) {
    guard provider == .claude else { return }
    lastTeammateTurnAt = max(at, lastTeammateTurnAt ?? at)
    let isOver = lastCleanTurnEndAt.map { $0 >= at } ?? false
    if let due = reportDue, at >= due.since {
      reportDue = isOver ? nil : ReportDue(since: due.since, recordedAt: at)
    }
    if [lastCleanTurnEndAt, lastPromptSubmittedAt].contains(where: { $0.map { $0 >= at } ?? false }) { return }
    switch phase {
    case .exited:
      return
    case .working, .dialog, .compacting, .compacted:
      break
    case .notStarted, .ready, .restarted, .failed, .interrupted:
      if let phaseAt, phaseAt >= at { return }
      setPhase(.working(since: at), at: at)
    }
    noteTurnStart(at: at)
  }

  /// A teammate's report due with no record of its turn ends by its bound (review-cl5d S5): `reportWaitSeconds`
  /// after the later of what said it is due and the pane's newest main-chain signal, with the transcript read to its
  /// end (`isTranscriptCaughtUp`: no record still to read). The transcript's alone (review-cl5d SHOULD-3a): the screen
  /// keeps its own guard, rule 4's `recentOutput`, which this ends nothing of — so a lane that changes rule 4 changes
  /// it in one place. A report whose record was read waits for that turn's end instead. `AgentPaneSignals` asks at
  /// each drain's end.
  func endingReportWait(now: Date, isTranscriptCaughtUp: Bool) -> AgentInputStateMachine {
    guard let due = reportDue, due.recordedAt == nil, isTranscriptCaughtUp,
      now.timeIntervalSince(max(due.since, lastMainChainSignalAt ?? due.since)) >= Self.reportWaitSeconds
    else { return self }
    var next = self
    next.reportDue = nil
    return next
  }

  /// Signals that say nothing of what the pane's own main chain did: Claude's idle notice (about 60 s after every
  /// turn end), a sign-in notice, and a sub-agent's line.
  static func saysNothingOfTheMainChain(_ kind: AgentSignal.Kind) -> Bool {
    switch kind {
    case .notice(.idlePrompt), .notice(.authSuccess), .subAgent: true
    default: false
    }
  }

  /// The open turn starts at its first sign of work and closes at its end, failed or clean, or the exit — never at
  /// an older turn's failure read late. `windowAt`: where its window places the signal (`AgentSignal.windowAt`: a Claude hook line's
  /// helper birth, lane-mark8 item 1); every other rule goes by `at`. `toolUseID`: the tool call a `PreToolUse` or `PostToolUse` is of (lane-mark9 item 1).
  private mutating func trackOpenTurn(_ kind: AgentSignal.Kind, at: Date, windowAt: Date, isBorn: Bool, toolUseID: String?) {
    switch kind {
    case .turnStarted(let turnID, _):
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
      if provider == .codex, let turnID, !openCodexTurns.contains(where: { $0.id == turnID }) {
        openCodexTurns.append(OpenCodexTurn(id: turnID, startedAt: at, arrival: arrivals))
      }
    case .promptSubmitted, .automaticPrompt:
      // Claude starts such a turn only once the last one is over: one still open ended with no line Corc read (an interrupt writes none). Its
      // window is left out, so nothing born in it is placed as the agent's work (lane-mark6 item 1). The machine's own open turn stays as it was.
      if provider == .claude, openTurnStartedAt != nil { turnWindows = turnWindows.opening(at: windowAt, isBorn: isBorn) }
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
    case .toolStarted:
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
      // The pane's own tool call (a sub-agent's never comes here): what is born in it is the agent's work, also in the turn's last moments (lane-mark7 item 2). Claude's lines
      // name their call by its `tool_use_id`, and pair by it (lane-mark9 item 1): a `PostToolUse` of another call ends nothing. A line with none pairs by count, with the other
      // lines that have none. Codex's records come by their own way (`notingCodexToolCall`).
      if provider == .claude { turnWindows = turnWindows.startingToolCall(toolUseID, at: windowAt) }
    case .toolFinished:
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
      if provider == .claude { turnWindows = turnWindows.endingToolCall(toolUseID, at: windowAt, isBorn: isBorn) }
    case .midTurnPrompt, .permissionRequested, .compactionStarted, .notice(.autoResume(.fired)):
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
    case .promptRecorded:
      guard provider == .codex else { return }
      noteTurnStart(at: at, windowAt: windowAt, isBorn: isBorn)
      if !openCodexTurns.isEmpty { openCodexTurns[openCodexTurns.count - 1].hasPrompt = true }
    case .turnFailed where isEarlierTurnsFailure(at: at):
      break
    case .turnFailed, .sessionEnded:
      noteTurnEnd(at: windowAt, isBorn: isBorn)
      openCodexTurns = []
      automaticTurnStartedAt = nil
    case .turnEnded, .turnAborted, .sessionStarted, .notice, .compactionFinished, .limitReported, .unrecognized,
      .goalCommand, .automaticPromptRecorded, .teammateTurnRecorded, .promptAbsorbed, .subAgent, .screenDialogShown,
      .screenDialogGone:
      break  // a turn end closes its turns itself (`applyTurnEnd`, `closeAbortedTurn`); a record opens its own
    }
  }

  /// A Claude failure stamped before the open turn started: an older turn's, read late. Codex's records come in
  /// order from one file, so its failures always end the turn open now.
  private func isEarlierTurnsFailure(at: Date) -> Bool {
    guard provider == .claude, let start = openTurnStartedAt else { return false }
    return at < start
  }

  /// The open turn's first sign of work, with its place in arrival order; a later one changes nothing. Its window opens at `windowAt` (`turnWindows`): when that sign's hook
  /// run was born, for a Claude hook line (lane-mark8 item 1), else `at`.
  private mutating func noteTurnStart(at: Date, windowAt: Date? = nil, isBorn: Bool = false) {
    guard openTurnStartedAt == nil else { return }
    openTurnStartedAt = at
    openTurnStartArrival = arrivals
    turnWindows = turnWindows.opening(at: windowAt ?? at, isBorn: windowAt != nil && isBorn)
  }

  /// One of Corc's own Claude hook runs (lane-mark8 item 2): at an event Claude runs the owner's own hooks of too (`ClaudeHookEvent.isHookBatch`), what the CLI starts beside it is
  /// a hook. Noted as its line is read, whatever its line says next: when its helper was born, and whose event it was. Any other line, or a Codex pane, changes nothing.
  public func notingHookRun(_ event: ClaudeHookEvent) -> AgentInputStateMachine {
    guard provider == .claude, event.generation == generation, let stamped = AgentTurnWindows.HookStamp.Event(rawValue: event.name) else { return self }
    var next = self
    next.turnWindows = turnWindows.notingHookStamp(at: event.bornAt ?? event.at, agent: event.stampAgent, event: stamped, isBorn: event.bornAt != nil)
    return next
  }

  /// A record of the main thread's own tool call in a Codex rollout, stamped `at` (lane-mark7 item 2): its window opens or closes in the turn that runs. Nothing else of the pane
  /// changes, and nothing outside a turn: the windows place no call then (`AgentTurnWindows.startingToolCall`).
  func notingCodexToolCall(_ edge: CodexToolCallEdge, at: Date) -> AgentInputStateMachine {
    guard provider == .codex else { return self }
    var next = self
    switch edge {
    case .started(let id): next.turnWindows = turnWindows.startingToolCall(id, at: at)
    case .ended(let id): next.turnWindows = turnWindows.endingToolCall(id, at: at)
    }
    return next
  }

  /// The open turn ended, and its window ends at `at`: when the end's hook run was born, for a Claude hook line (lane-mark8 item 1). `isBorn`: it was, so its stamp reaches less
  /// (lane-mark10 item 1).
  private mutating func noteTurnEnd(at: Date, isBorn: Bool = false) {
    openTurnStartedAt = nil
    openTurnStartArrival = nil
    pendingOwnTools = 0
    turnWindows = turnWindows.closing(at: at, isBorn: isBorn)
  }

  /// A prompt submission is applied. One that took the owner's own typed Enter proves the pane's keys reach
  /// its prompt: a prompt notice Corc could tie to no agent holds no longer.
  private mutating func noteSubmission(_ submission: PromptSubmission) {
    lastSubmission = submission
    if submission.userEnterAt != nil { subAgents.endUnattributedNotice() }
  }

  private enum CodexTurnClose {
    /// No turn is open now; `turn`: the closed one, nil when its start was never read.
    case closed(turn: OpenCodexTurn?)
    /// A nested turn ended while an older one runs on (review-cxw R1).
    case parentRunsOn
    /// A `task_complete` of a turn Corc did not see start, while one is open (review-cxw S1).
    case otherTurn
  }

  /// Closes Codex turn `id` at its `task_complete`. A user's own turn ends every older one: Codex started
  /// it only when idle, so an older turn still listed was interrupted with no end record read (probe P7).
  private mutating func closeCodexTurn(_ id: String) -> CodexTurnClose {
    guard let index = openCodexTurns.firstIndex(where: { $0.id == id }) else {
      return openCodexTurns.isEmpty ? .closed(turn: nil) : .otherTurn
    }
    let turn = openCodexTurns.remove(at: index)
    if turn.hasPrompt { openCodexTurns.removeAll { $0.startedAt <= turn.startedAt } }
    return openCodexTurns.isEmpty ? .closed(turn: turn) : .parentRunsOn
  }

  /// Codex `turn_aborted` (review-cxw R1): its turn is closed, but an interrupted turn is no turn end —
  /// with none left open the pane holds as interrupted until the next clean `task_complete`. One with no
  /// `turn_id` closes the only open turn; with two or more open it names none, so it closes none
  /// (review-cxr): a wrong guess could release the pane at the other turn's end while one still runs,
  /// and closing none only holds the pane until every listed turn ends or a user's turn ends them.
  private mutating func closeAbortedTurn(_ id: String?, at: Date) {
    if let id {
      openCodexTurns.removeAll { $0.id == id }
    } else if openCodexTurns.count == 1 {
      openCodexTurns.removeAll()
    }
    guard openCodexTurns.isEmpty else { return }
    noteTurnEnd(at: at)
    setPhase(.interrupted(since: at), at: at)
  }

  /// A phase change. One-sided (delta A): a hold — working, a dialog, a compaction, a restart, a
  /// failed turn, the end — always applies in arrival order, even when the wall clock stepped back; a
  /// release (ready) stamped before the phase applied last is refused, so a late, older `Stop` never
  /// opens a pane.
  private mutating func setPhase(_ newPhase: Phase, at: Date) {
    if case .ready = newPhase, let phaseAt, at < phaseAt { return }
    if case .dialog = newPhase { isDialogAnswered = false }
    phase = newPhase
    phaseAt = at
  }

  /// A Codex pane's screen shows a captured overlay at `at`. The stamp is a look's, not a record's, so it moves no `phaseAt`: a
  /// turn end Codex stamped just before the look, read just after it, still releases the pane. The phase it covers comes back with
  /// `leaveScreenDialog`. No Enter is dropped (`DraftTracker.dialogShown` is Claude's): each key has its own look.
  private mutating func enterScreenDialog(isPermission: Bool, at: Date) {
    guard provider == .codex, phase != .exited else { return }
    if case .dialog = phase {} else { phaseUnderDialog = phase }
    formGoneLooks = 0
    phase = .dialog(since: at, isPermission: isPermission)
  }

  /// A look found the overlay gone. The phase under it comes back; a turn it covered works from now on. A record that moved the
  /// phase meanwhile stands. What was typed into a form went with it.
  private mutating func leaveScreenDialog(at: Date) {
    guard provider == .codex else { return }
    formGoneLooks += 1
    if formGoneLooks >= 2 {
      hasFormText = false
      formGoneLooks = 0
    }
    guard case .dialog = phase else { return }
    let under = phaseUnderDialog ?? .working(since: at)
    phaseUnderDialog = nil
    if case .working = under {
      phase = .working(since: at)
    } else {
      phase = under
    }
  }

  /// Whether a look's overlay needs a signal: a dialog that doesn't show yet, one of another sort, or a form's text to let go.
  func needsScreenDialogSignal(for reading: CodexOverlayLook.Reading) -> AgentSignal.Kind? {
    guard provider == .codex, phase != .exited else { return nil }
    switch reading {
    case .cannotTell:
      return nil
    case .noOverlay:
      if case .dialog = phase { return .screenDialogGone }
      return hasFormText ? .screenDialogGone : nil
    case .shows(let kind):
      if case .dialog(_, kind.isPermission) = phase { return nil }
      return .screenDialogShown(isPermission: kind.isPermission)
    }
  }

  /// A clean turn end clears what happened before it: the failed turn, the unknown signal, the
  /// breaker opened before it. A late Stop stamped before them clears nothing newer (review #9). A usage
  /// limit reported while this turn ran is this turn's own — Codex reports it in a token count before the
  /// turn's clean `task_complete` — so only a turn that started after it clears it (review-cxw M2, R3: the
  /// ending turn's own start). A Codex turn whose start was never read counts the limit as its own (R2,
  /// fail closed). Codex's records come from one file, read in order, so for Codex "after" is arrival
  /// order: a limit and the next turn's start can share a millisecond (lane-cx5 residual). A Codex
  /// `task_complete` releases the pane only when no turn is left open (S1, R1).
  private mutating func applyTurnEnd(_ end: TurnEnd, at: Date, windowAt: Date, isBorn: Bool) {
    var turnStartedAt = openTurnStartedAt
    var turnStartArrival = openTurnStartArrival
    if provider == .codex, let ended = end.turnID {
      switch closeCodexTurn(ended) {
      case .otherTurn:
        unrecognized = Unrecognized(at: at, reason: "Codex ended a turn other than the one it started.")
        return
      case .parentRunsOn:
        return
      case .closed(let turn):
        // An unread `task_started` is an unknown start: the first user message read may be a steer that
        // came after the limit (review-cxr P1c), so it never stands in for the start.
        turnStartedAt = turn?.startedAt
        turnStartArrival = turn?.arrival
        if turn != nil { answerEnterByCorcsTurn() }
      }
    }
    let isTurnsOwnLimit: (TurnBlock) -> Bool
    if provider == .codex {
      let limitArrival = lastLimitArrival
      isTurnsOwnLimit = { _ in turnStartArrival.map { start in limitArrival.map { $0 > start } ?? true } ?? true }
    } else {
      let limitsBefore = turnStartedAt ?? at
      isTurnsOwnLimit = { $0.since >= limitsBefore }
    }
    drafts.turnEnded(at: at)
    setPhase(.ready(since: at, turnEnd: end), at: at)
    subAgents.endPermissionRequests(through: at)
    endReport(turnEndedAt: at, turnStartedAt: turnStartedAt)
    // The newest list wins, an empty one too: a `Stop` stamped before the one that set it is read late.
    if lastCleanTurnEndAt.map({ at >= $0 }) ?? true { listedDependents = end.dependents }
    lastCleanTurnEndAt = max(at, lastCleanTurnEndAt ?? at)
    clearBlocks(through: at, keepingLimit: isTurnsOwnLimit)
    if let breaker, breaker.openedAt < at { self.breaker = nil }
    noteTurnEnd(at: windowAt, isBorn: isBorn)
    openCodexTurns = []
    automaticTurnStartedAt = nil
  }

  /// Codex only: a turn Corc typed ran to its end, so an unseen Enter from before Corc's write is answered (CX8d). The box was clear enough to take the write, and nothing the owner typed is in
  /// it: a draft would have held the write. An Enter typed after the write stands. So does anything with a turn that was aborted, or whose start or prompt was never read: only a whole turn says so.
  /// Claude keeps its Enter: no look or turn but the owner's prompt answers one there.
  private mutating func answerEnterByCorcsTurn() {
    guard let write = lastAutomationWriteAt, let submission = lastSubmission, submission.userEnterAt == nil, submission.at >= write else { return }
    drafts.answerEnter(through: write)
  }

  /// The transcript record of a completion turn whose `UserPromptSubmit` line was lost (review-cl1b
  /// LOW-2). It may be read late — after that turn's `Stop`, or the owner's next prompt — so it opens the
  /// turn only when nothing since its time ended or replaced it: a clean turn end, a prompt, a failed turn,
  /// a session start or end. A turn that already shows (its tool, a dialog) is that turn.
  private mutating func applyAutomaticRecord(at: Date) {
    guard provider == .claude else { return }
    if [lastCleanTurnEndAt, lastPromptSubmittedAt].contains(where: { $0.map { $0 >= at } ?? false }) { return }
    switch phase {
    case .exited:
      return
    case .working, .dialog, .compacting, .compacted:
      break
    case .notStarted, .ready, .restarted, .failed, .interrupted:
      if let phaseAt, phaseAt >= at { return }
      setPhase(.working(since: at), at: at)
    }
    if automaticTurnStartedAt == nil { automaticTurnStartedAt = at }
    if openTurnStartedAt == nil {
      openTurnStartedAt = at
      turnWindows = turnWindows.opening(at: at)
    }
  }

  /// `keepingLimit`: whether a usage-limit block is the ending turn's own, which stands (nil, a fresh
  /// start: never).
  private mutating func clearBlocks(through at: Date, keepingLimit isTurnsOwnLimit: ((TurnBlock) -> Bool)? = nil) {
    if let block, block.since <= at {
      if case .usageLimit = block.kind, isTurnsOwnLimit?(block) == true {
        // Reported during the turn that just ended: it stands.
      } else {
        self.block = nil
      }
    }
    if let unrecognized, unrecognized.at <= at { self.unrecognized = nil }
  }

  private mutating func addBlock(_ failure: TurnFailure, at: Date) {
    block = block?.combining(failure) ?? TurnBlock(error: failure.error, kind: failure.kind, since: at)
    if case .usageLimit = failure.kind { lastLimitArrival = arrivals }
  }

  /// §3.4 rule 2: fresh only for `startup`, or `resume` at launch with no turn since — and only for
  /// Claude: a Codex pane's turn state comes from its rollout alone and waits for its first
  /// `task_complete` (I25), so a session start changes nothing there. A fresh start clears a failed turn.
  private mutating func applyStart(_ source: SessionStartSource, at: Date) {
    guard provider == .claude else { return }
    // A compaction's start fires inside the turn it compacts; any other start is a new session.
    if source != .compact { automaticTurnStartedAt = nil }
    let isFresh = source == .startup || (source == .resume && !hasTurnActivity)
    if isFresh {
      setPhase(.ready(since: at, turnEnd: nil), at: at)
      subAgents.endAllPermissionRequests()
      reportDue = nil
      pendingOwnTools = 0
      clearBlocks(through: at)
      return
    }
    switch source {
    case .compact: setPhase(.compacting(since: at), at: at)
    case .other(let raw):
      unrecognized = Unrecognized(at: at, reason: "Claude started a session in a way Corc does not know (\(raw)).")
    case .startup, .resume, .clear: setPhase(.restarted(since: at), at: at)
    }
  }

  private mutating func applyNotice(_ notice: AgentNotice, at: Date) {
    switch notice {
    case .permissionPrompt: applyDialogNotice(isPermission: true, at: at)
    case .elicitationDialog: applyDialogNotice(isPermission: false, at: at)
    case .idlePrompt, .authSuccess: break
    case .autoResume(let resume):
      lastAutoResumeNotice = resume
      switch resume {
      case .fired:
        setPhase(.working(since: at), at: at)
      case .disabled, .stale:
        // Claude waits at its limit screen (paid options) or for an Enter: a usage limit, even
        // with no `StopFailure` seen (review #6).
        let hit = UsageLimitHit(subscription: subscription, window: .unknown, resetsAt: nil, observedAt: at)
        addBlock(TurnFailure(error: "quota_auto_resume_\(resume.rawValue)", kind: .usageLimit(hit)), at: at)
      }
    case .other(let raw):
      unrecognized = Unrecognized(at: at, reason: "Claude showed a notice Corc does not know (\(raw)).")
    }
  }

  /// Claude's notice that a permission prompt or an elicitation dialog shows (about 6 s after it does). It
  /// carries no agent id, so a teammate's prompt and the pane's own look the same (review-cl4 SHOULD-B, review-H
  /// SHOULD 2). It is the pane's own only when the pane's own tool call is pending — a main-chain `PreToolUse`
  /// with no `PostToolUse` yet, in a turn that has not ended: its own prompt always follows its own tool call.
  /// Any other such notice is a sub-agent's prompt, or one Corc can't place: it moves no phase of the pane
  /// (read as the pane's own it left an idle lead in a dialog for good, and a full lead "busy"), and holds
  /// writes as a sub-agent's prompt does (`SubAgentWatch.notePromptNotice`). Codex has no such notice.
  private mutating func applyDialogNotice(isPermission: Bool, at: Date) {
    drafts.dialogShown(at: at)
    guard provider == .claude, !(isTurnPhase && pendingOwnTools > 0) else {
      return setPhase(.dialog(since: at, isPermission: isPermission), at: at)
    }
    subAgents.notePromptNotice(at: at, isPermission: isPermission)
    isDialogAnswered = false
  }

  private static func isFailureReport(_ kind: AgentSignal.Kind) -> Bool {
    switch kind {
    case .turnFailed, .limitReported: true
    default: false
    }
  }

  private static func isTurnActivity(_ kind: AgentSignal.Kind) -> Bool {
    switch kind {
    case .sessionStarted, .notice, .sessionEnded, .unrecognized, .goalCommand, .subAgent: false
    default: true
    }
  }

  /// Records a user key, paste or drop in this pane (from the keystroke tap, I1b). `isSubmitKey`: the
  /// input was a typed Enter (it may send the draft); everything else may leave a draft in the prompt.
  /// `isTextEdit`: it only typed or erased text — text, a paste or drop, Backspace (lane-rsafe); false for any
  /// other key, and for any input not known to be that.
  /// An Enter while a dialog shows answers the dialog and never counts as sending a draft. I1b drains
  /// the spool before recording each Enter, so a dialog's signal is applied first; one that still
  /// arrives late drops the Enters stamped at or after it. Keys before the answer stay draft input
  /// (a digit or an arrow picks the answer, but a draft can't be told apart): fail safe.
  /// `isSendNow`: Claude's send-now chord, Ctrl-Return or Ctrl-X Ctrl-S (lane-sendnow). In a Claude pane it is an
  /// Enter: it may send the draft, and only a submission that takes it proves it did. While a dialog waits for its
  /// answer it is no answer (Claude binds only Enter there) and no Enter: draft input, as in a Codex pane.
  ///
  /// `codexLook`: a Codex pane's screen as this key went in (CX3, #58). A key whose own look positively reads an overlay is a dialog
  /// key: no draft, no `lastPromptInputAt`, and any number of them. Any other key is draft input, whatever the phase says: a pane
  /// with no look (a key kept before its monitor, no view), an unknown overlay, frames in flight at the look, or a look that can't
  /// be newer than the key before it (`dialogKeyKind`). Fail closed: a phantom draft holds automation; a draft missed lets Corc
  /// type onto it. A form's text goes with the form (`hasFormText`).
  public func recordingUserInput(
    at time: Date, isSubmitKey: Bool, isSendNow: Bool = false, isTextEdit: Bool = false, codexLook: CodexOverlayLook? = nil
  ) -> AgentInputStateMachine {
    var next = self
    next.lastUserInputAt = max(time, lastUserInputAt ?? time)
    if let kind = dialogKeyKind(codexLook, at: time) {
      next.lastDialogKey = DialogKey(at: time, framesTaken: codexLook?.framesTaken)
      if kind == .form, !isSubmitKey { next.hasFormText = true }
      return next
    }
    if !isAnsweringDialog { next.lastPromptInputAt = max(time, lastPromptInputAt ?? time) }
    let isSendNowEnter = isSendNow && provider == .claude && !isAnsweringDialog
    switch (isSubmitKey || isSendNowEnter, phase) {
    case (false, _): next.drafts.recordDraftInput(at: time, isTextEdit: isTextEdit, isOnSideBox: codexLook?.isOnSideBox == true)
    case (true, _) where isAnsweringDialog: next.isDialogAnswered = true
    case (true, .working), (true, .compacting), (true, .compacted), (true, .dialog):
      next.drafts.recordEnter(at: time, midTurn: true)
    case (true, _): next.drafts.recordEnter(at: time, midTurn: false)
    }
    return next
  }

  /// A Claude dialog shows — the pane's own, or a sub-agent's permission prompt — and has had no answering Enter
  /// yet: input goes to it, not to the prompt. Never a Codex pane's: each of its keys has its own look (`dialogKeyKind`).
  private var isAnsweringDialog: Bool {
    guard provider == .claude, !isDialogAnswered else { return false }
    if case .dialog = phase { return true }
    return subAgents.hasOpenPermissionRequest
  }

  /// The overlay a Codex pane's key at `time` went to, if `look` proves one: a look at this key that reads a captured overlay, with
  /// every frame read so far in the view, and — after an earlier key at an overlay, which may have closed it — newer than that key:
  /// the view took a frame since, or `dialogKeySettleSeconds` passed.
  func dialogKeyKind(_ look: CodexOverlayLook?, at time: Date) -> CodexApprovalKind? {
    guard provider == .codex, let look, let kind = look.kind, look.framesInFlight == 0 else { return nil }
    guard let before = lastDialogKey else { return kind }
    if let taken = look.framesTaken, let then = before.framesTaken, taken > then { return kind }
    return time.timeIntervalSince(before.at) >= Self.dialogKeySettleSeconds ? kind : nil
  }

  /// The user typed text the CLI never took (`DraftTracker`): retiring the pane now would lose it
  /// (CT-76). Fail safe — a key that only picked a dialog's answer counts too. An exited CLI took its
  /// prompt with it.
  public var hasUnsentDraft: Bool {
    phase != .exited && (drafts.pendingSince != nil || hasFormText)
  }

  /// What `hasUnsentDraft` holds, as of `now`: typed text, or only an Enter Corc saw no prompt record
  /// for (a `/` command, lane-cx3 S3). nil when nothing is unsent, or the CLI exited — or when `look` saw the input box
  /// empty and that answers it, by the one rule the verdict uses (`isUnsentInputAnswered`): the owner erased the text, and
  /// nothing is left to lose (lane-rsafe); on Codex, its idle main box stood after an Enter no record took (CX8's review, F1).
  /// `terminal`: what says the box stood quiet; with none it didn't. The rotation asks this right before it would end the session,
  /// so it reads as a write's first check does.
  /// Text typed into a Codex form that still shows is one too: it is no draft for a write, but retiring the pane would lose it.
  public func unsentInput(now: Date, seen look: ClaudeBoxLook? = nil, terminal: TerminalModeTracker? = nil) -> UnsentInput? {
    guard phase != .exited else { return nil }
    if hasFormText { return .draft }
    guard let pending = drafts.pending(asOf: now) else { return nil }
    // What a settled look answered stays answered, whatever this look can read (CX8d, CX8g). So does an Enter Corc's own turn answered.
    if drafts.isAnswered(since: pending.since) || (pending.kind == .unseenEnter && drafts.isEnterAnswered(since: pending.since)) { return nil }
    if let look, look.box == .empty {
      let settle = Self.boxSettle(for: .handoffRequest)
      let isQuiet = terminal?.isQuiet(for: settle.afterKey, now: look.at) ?? false
      if isUnsentInputAnswered(pending.kind, byEmptyBoxAt: look.at, settle: settle, isBoxQuiet: isQuiet) { return nil }
    }
    return pending.kind
  }

  /// Codex only: `look` read its idle main box, and that box has stood settled. What that answers is gone for good (CX8d, the first real rotation). Before, each look decided alone, so one read just
  /// after Corc's own banner changed the pane's height (`LookAcrossResizeTests`) brought an Enter back, and threw away a finished handoff. The strictest settle of the kinds that stand on the box (a
  /// message's), the box's own rule, between turns only. It answers (CX8g, the second on-screen run: an idle pane waited for a prompt that nothing would send):
  /// - whatever input is unsent, with no Enter still in its window: an empty box means nothing is left, and text erased by ctrl-U, an Enter that ran a `/` command and an arrow key all leave one;
  /// - the breaker, which only a clean turn closed before, and an idle pane never has one;
  /// - Corc's own write left in the box: this look shows it is gone.
  /// A box that holds text never reads empty, and a look that can't read answers nothing.
  public func notingBoxLook(_ look: ClaudeBoxLook, terminal: TerminalModeTracker) -> AgentInputStateMachine {
    guard provider == .codex, look.box == .empty, !isTurnPhase, phase != .exited else { return self }
    let settle = Self.boxSettle(for: .message)
    guard terminal.isQuiet(for: settle.afterKey, now: look.at) else { return self }
    var next = self
    if let pending = drafts.pending(asOf: look.at), isAnsweredByCodexIdleBox(seenAt: look.at, settle: settle, isBoxQuiet: true) {
      next.drafts.answer(through: pending.since)
    }
    if let opened = breaker?.openedAt, opened.addingTimeInterval(settle.afterKey) <= look.at { next.breaker = nil }
    if let left = writeLeftInBox, left.at.addingTimeInterval(settle.afterKey) <= look.at { next.writeLeftInBox = nil }
    return next
  }

  /// Corc is about to write into the pane. A prompt recorded after it, with no Enter of the owner's, is Corc's turn (`answerEnterByCorcsTurn`).
  func notingAutomationWrite(at time: Date) -> AgentInputStateMachine {
    var next = self
    next.lastAutomationWriteAt = max(time, lastAutomationWriteAt ?? time)
    return next
  }

  /// The prompt Claude's hook read at `time` as a background task's completion was the owner's own: its
  /// transcript record says a person typed it (review-cl1b LOW-1, an owner's prompt that is a whole
  /// notification). It is a prompt submission after all: it takes its Enter and moves the prompt time, and
  /// the turn it opened, while still open, is not one Claude started. The phase stays as it is: the record
  /// may be read after that turn's end.
  func recordingOwnerSubmission(at time: Date) -> AgentInputStateMachine {
    guard provider == .claude else { return self }
    var next = self
    next.lastPromptSubmittedAt = max(time, lastPromptSubmittedAt ?? time)
    next.noteSubmission(PromptSubmission(at: time, userEnterAt: next.drafts.submission(at: time)))
    if automaticTurnStartedAt == time { next.automaticTurnStartedAt = nil }
    return next
  }

  /// The Enter a Claude `UserPromptSubmit` at `time` would take, left where it is (V1j delta 1), and whether
  /// it was typed during a turn.
  func enterMatch(forSubmissionAt time: Date) -> (at: Date, wasMidTurn: Bool)? {
    drafts.match(forSubmissionAt: time)
  }

  /// The transcript said who started the turn of the `UserPromptSubmit` at `time`, whose Enter was held
  /// (`applying(_:holdsEnter:)`), or it never said in time. `isTaken`: a person did, or no one said — it is
  /// that prompt's submission now, with the Enter, as it would have been at once. Else Claude started it: the
  /// Enter goes back untaken, and nothing was submitted (V1j delta 1).
  func endingEnterHold(of time: Date, isTaken: Bool) -> AgentInputStateMachine {
    var next = self
    let enter = next.drafts.endHold(of: time, isTaken: isTaken)
    if isTaken { next.noteSubmission(PromptSubmission(at: time, userEnterAt: enter)) }
    return next
  }

  /// The open Claude turn was Claude's own after all: its prompt looked typed, but its transcript record says
  /// Claude started it — a cron or `/loop` fire, an auto-continuation (V1j delta 1). While it runs it is read
  /// as a background task's turn is (`turnSettle`). `time`: when it started. The phase stays as it is.
  func notingTurnStartedOnItsOwn(at time: Date) -> AgentInputStateMachine {
    guard provider == .claude, isTurnPhase, automaticTurnStartedAt == nil else { return self }
    var next = self
    next.automaticTurnStartedAt = time
    return next
  }

  /// A Claude `Stop` just applied waited for word of its turn's end, which came at `time` (V1l R1,
  /// `ClaudeStopConfirmation`). An Enter typed while it waited was typed during that turn — Claude still ran
  /// its Stop hooks, and queues such a prompt — but after the `Stop`'s own stamp: its match window runs from
  /// `time`, as a mid-turn Enter's does from its turn's end. Without it, that Enter would never lapse.
  func notingTurnEndConfirmed(at time: Date) -> AgentInputStateMachine {
    guard provider == .claude else { return self }
    var next = self
    next.drafts.turnEnded(at: time)
    return next
  }

  /// Corc's own write stayed in a Codex pane's box, with no Enter (CX8g). A later write holds in its own words until it is gone (`notingBoxLook`, a prompt's record). Claude's panes are as before.
  func notingWriteLeftInBox(_ kind: WriteKind, at time: Date) -> AgentInputStateMachine {
    guard provider == .codex else { return self }
    var next = self
    next.writeLeftInBox = WriteLeftInBox(kind: kind, at: time)
    return next
  }

  /// Opens the circuit breaker after an unconfirmed write (§3.4). It closes at the next clean turn end; on Codex, at a settled look at its idle main box too (`notingBoxLook`).
  public func openingBreaker(at time: Date, reason: String) -> AgentInputStateMachine {
    var next = self
    next.breaker = Breaker(openedAt: time, reason: reason)
    return next
  }

  public var isBreakerOpen: Bool { breaker != nil }

  /// The reading-based full-context trigger (final #2): a reading whose used tokens meet or pass the
  /// window blocks the pane — but only an exact status-line reading of THIS generation, taken after its
  /// last clean turn end. Pass the reading as of now (`ContextReading.aged`): an estimated
  /// (post-compaction, a pane whose self-check can't vouch for it) or stale reading
  /// never sets it; it can only raise rotation pressure. A pane that is already blocked keeps its block.
  public func noting(_ reading: ContextReading) -> AgentInputStateMachine {
    guard block == nil, reading.label == .exact, reading.source == .claudeStatusLine, reading.caveats.isEmpty,
      reading.generation == generation, let observed = reading.observedAt, let end = lastCleanTurnEndAt,
      observed > end, reading.meetsWindow
    else { return self }
    var next = self
    let exhaustion = ContextExhaustion(source: .reading, requestTokens: reading.usedTokens, limitTokens: reading.windowTokens)
    next.block = TurnBlock(error: "context_full", kind: .contextExhausted(exhaustion), since: observed)
    return next
  }

  // MARK: State

  public var state: AgentInputState {
    if phase == .exited { return .exited }
    if let block { return block.state }
    if let unrecognized { return .unknown(unrecognized.reason) }
    if subAgents.hasOpenPermissionRequest { return .awaitingPermission }
    switch phase {
    case .notStarted: return .starting
    case .working, .compacting: return .working
    case .dialog: return .awaitingPermission
    case .compacted: return .unknown(InjectionHold.compactionUnconfirmed.text)
    case .restarted: return .unknown(InjectionHold.sessionRestarted.text)
    case .failed: return .unknown("The last turn ended on an error.")
    case .interrupted: return .unknown(InjectionHold.turnInterrupted.text)
    case .exited: return .exited
    case .ready(let since, _):
      if let draft = drafts.pendingSince { return .userDrafting(since: draft) }
      return .atPrompt(since: since)
    }
  }

  /// Whether a turn may still start here, or runs now (C0b2 R5): what a rotation looks at before it retires
  /// the CLI. Claude: any open turn runs. One Claude started on its own — when a background task finishes
  /// (V1h V2), a cron fires or it auto-continues (V1j delta 1), or a notification came into the turn (V1j
  /// delta 2) — is `backgroundTaskTurnRunning`; it starts with no settle window to wait out (it may come
  /// minutes later), and the rotation's A9 sees it start too. Any other open turn is `turnRunning`: one a prompt
  /// started (A9 stops a rotation for that one as well), and one that started with NO `UserPromptSubmit` at
  /// all — a teammate's idle notice starts one live (V1n; review-rot4), and A9 never hears of it. So the look
  /// never answers "settled" over a Claude turn its own lifecycle signals show open (review-install MUST-1):
  /// retiring the CLI then would end its work mid-turn. A sub-agent's hook lines open no turn. Codex: a turn
  /// running is `turnRunning`; a turn end younger than `codexTurnSettleSeconds` is `settling`, since a goal
  /// continuation starts with no input right after one. A turn that started meanwhile shows as running once
  /// its `task_started` is read.
  public func turnSettle(now: Date) -> TurnSettle {
    guard provider == .codex else {
      guard isTurnPhase else { return .settled }
      return automaticTurnStartedAt != nil ? .backgroundTaskTurnRunning : .turnRunning
    }
    switch phase {
    case .working, .dialog, .compacting, .compacted:
      return .turnRunning
    case .ready(let since, .some):
      let remaining = since.addingTimeInterval(Self.codexTurnSettleSeconds).timeIntervalSince(now)
      return remaining > 0 ? .settling(remaining) : .settled
    case .notStarted, .ready, .restarted, .failed, .interrupted, .exited:
      return .settled
    }
  }

  /// The turn end the pane sits at, if it sits at one.
  public var lastTurnEnd: TurnEnd? {
    if case .ready(_, let end) = phase { return end }
    return nil
  }

  private var workingSince: Date? {
    if case .working(let since) = phase { return since }
    return nil
  }

  /// A turn is open in the pane by its own lifecycle signals: its work, a dialog it waits at, or its
  /// compaction — whatever else the state says (a full context reported while it runs, say). The rotation
  /// never starts a Corc-built handoff over one (`RotationObservationMaker`).
  public var isTurnOpen: Bool { isTurnPhase }

  /// What a rotation would end with this Claude session's process, as far as the session has said
  /// (review-install S1): the teammates, background sub-agents and scheduled tasks its newest clean turn end
  /// listed, plus every agent first seen after it, plus — when more agents seen before it sent a line since than
  /// it listed — those. So: "alive at the last `Stop`, or seen since". It is only as fresh as that `Stop`: an agent that ended after
  /// it stays here until the session's next turn end (in practice a sub-agent's result, a teammate's message
  /// or its idle notice starts one), and an empty list there clears it. Stale means held, never passed: the
  /// owner has Rotate Anyway. None for an exited CLI. Codex: its sub-agents, each one's own rollout read (CX8).
  public var dependents: SessionDependents {
    guard phase != .exited else { return .none }
    guard provider == .claude else { return codexSubAgentDependents }
    // An agent first seen after that turn end is in none of its lists: it always counts on top (review-hold
    // LOW 2: it must not hide behind a listed one that sits silent). One seen before it, with a line since, is
    // covered by the list as far as the list goes.
    let isSince = { (time: Date) in self.lastCleanTurnEndAt.map { time > $0 } ?? true }
    let newAgents = subAgents.agents.filter { isSince($0.firstSignalAt) }.count
    let olderSeenSince = subAgents.agents.filter { !isSince($0.firstSignalAt) && isSince($0.lastSignalAt) }.count
    var now = listedDependents
    let listed = now.agents
    now.subAgents += newAgents + max(0, olderSeenSince - listed)
    return now
  }

  /// The pane compacts now: `PreCompact` or `SessionStart(compact)` came, and no end of it.
  var isCompacting: Bool {
    if case .compacting = phase { return true }
    return false
  }

  /// A turn runs: its work, a dialog it waits at, or its compaction.
  private var isTurnPhase: Bool {
    switch phase {
    case .working, .dialog, .compacting, .compacted: true
    case .notStarted, .ready, .restarted, .failed, .interrupted, .exited: false
    }
  }

  /// The same machine knowing the session or a sub-agent did something at `at`. The newest counts. A launch time nobody knows says nothing.
  func notingCodexActivity(at: Date?) -> AgentInputStateMachine {
    guard provider == .codex, let at, at > .distantPast, at > codexActivityAt ?? .distantPast else { return self }
    var next = self
    next.codexActivityAt = at
    return next
  }

  /// Corc can't tell whether a Codex sub-agent ended, and nothing has happened for `CodexSubAgentDoubt.quietSeconds`: it goes on as if that sub-agent had ended (Chase, 2026-11-05: "Let go after 30 quiet min").
  /// Never with no activity to count from, and never while a sub-agent is known to run. It passes this hold and no other: a visible approval holds by its own rule.
  public func isCodexSubAgentDoubtLetGo(now: Date) -> Bool {
    guard provider == .codex, codexSubAgents == .cantTell, phase != .exited else { return false }
    guard let newest = [codexActivityAt, lastUserInputAt, openTurnStartedAt].compactMap({ $0 }).max() else { return false }
    return now.timeIntervalSince(newest) >= CodexSubAgentDoubt.quietSeconds
  }

  /// The same machine with what the pane's rollout says of its Codex sub-agents (M3).
  func seeingCodexSubAgents(_ liveness: CodexSubAgentLiveness, dependents: SessionDependents = .none) -> AgentInputStateMachine {
    var next = self
    next.codexSubAgents = liveness
    next.codexSubAgentDependents = dependents
    return next
  }

  // MARK: Verdict

  /// May Corc make a write of `kind` now? Allowed only when every rule of §3.4 holds; each rule
  /// that fails adds a hold with plain words.
  public func injectionVerdict(
    for kind: WriteKind, checkpoint: VerdictCheckpoint = .beforePaste, now: Date, context: VerdictContext
  ) -> InjectionVerdict {
    var holds: [InjectionHold] = []
    // Rule 1: a CLI version Corc can read (Codex: with its writes on), and no change the pane's own self-check found (`AgentPaneSignals.writeGate`).
    if case .paused(let pause) = context.writeGate { holds.append(.writesPaused(pause)) }
    // Rules 2–3: the last lifecycle signal is a clean turn end or a fresh session start.
    holds += lifecycleHolds
    // Rule 4: the output went quiet, and the CLI turned bracketed paste on. Codex: its turn end has
    // settled — a goal starts the next turn on its own, and a paste then lands in a busy composer.
    if checkpoint == .beforePaste, !isOutputQuiet(context, now: now) {
      holds.append(outputHold(for: kind, context))
    }
    if checkpoint == .beforePaste, case .settling = turnSettle(now: now) { holds.append(.turnSettling) }
    if !context.terminal.isBracketedPasteOn { holds.append(.pasteModeOff) }
    // Rule 5: no user input since the last prompt went in (Deliver Now overrides, PF9).
    if kind != .deliverNow, let hold = userInputHold(for: kind, now: now) { holds.append(hold) }
    // Rule 6: a failed turn, rotation hold, input lock, breaker, arbiter.
    if let block {
      if let hold = hold(for: block, kind: kind, checkpoint: checkpoint, now: now, context) { holds.append(hold) }
    } else if kind == .limitContinue {
      if let hold = relaunchedLimitHold(checkpoint: checkpoint, now: now, context) {
        holds.append(hold)
      } else {
        // A resumed Codex draws no record before its first prompt: the captured limit screen, its box the main one, is the look its first-turn hold waits for (#86 I8).
        holds.removeAll { $0 == .firstTurnPending }
      }
    }
    if context.isRotationHold, kind != .handoffRequest { holds.append(.rotationHold) }
    if context.isInputLocked { holds.append(.inputLocked) }
    // A fresh session that lost Plan mode waits for the owner (CX8): a typed write would start a turn in default mode. The owner's key ends the wait, and the owner's own click passes it. A rotation's
    // handoff request passes, as it passes the rotation hold: the wait goes on to the next fresh session.
    if context.isPlanModeWait, kind != .deliverNow, kind != .handoffRequest { holds.append(.planModeNotCarried) }
    // Nothing goes on top of Corc's own text (CX8g). Deliver Now takes what the box holds with it, on the owner's click, as it does an owner's draft.
    if kind != .deliverNow, let writeLeftInBox { holds.append(.ownWriteInBox(writeLeftInBox.kind)) }
    if kind != .deliverNow, let breaker { holds.append(.breakerOpen(breaker.reason)) }
    if case .busy(let reason) = context.arbiter { holds.append(.arbiterBusy(reason)) }
    // Rule 7 (CT-122): a Codex pane's screen shows its main conversation, and no key went in a moment ago:
    // it may have started Codex's effort animation, which draws rows cut with no "…" (review-cx9 DELTA 4).
    // Deliver Now included.
    if provider == .codex,
      let hold = CodexScreenReader.hold(for: context.codexScreen, lastKeyAt: lastUserInputAt, now: now), !holds.contains(hold)
    {
      holds.append(hold)
    }
    // Rule 8 (cl5a, PQ-3; Claude's CT-122): a Claude pane's screen shows its main conversation. A teammate's view
    // holds every write kind — Deliver Now, the handoff request and Continue too — at every check; a screen
    // Corc can't read holds before the first byte only (`ClaudeViewReader.hold`).
    if provider == .claude, let hold = ClaudeViewReader.hold(for: context.claudeView, checkpoint: checkpoint) {
      holds.append(hold)
    }
    // Rule 9 (M3; Chase, 2026-11-02: "Hold while a sub-agent runs"): no typed write while a Codex sub-agent may run, whoever asked: every
    // kind, the limit's continue included, at every check. A sub-agent's approval landing in the last moment before Enter could pick Allow,
    // and no look can call a CR back. When Corc can't tell, it holds, and only the owner's own click passes that one case (Chase, 2026-11-03:
    // "Hold, one click sends"): Deliver Now, never while a sub-agent is known to run, and it passes nothing else. A rotation's handoff request
    // passes it the same way, on the owner's Rotate Anyway on the banner that said so (`isSubAgentDoubtPassed`, CX8). After 30 quiet minutes every kind passes that one case too (Chase, 2026-11-05),
    // with no click, `limitContinue` included: a sub-agent that may run holds it, and so does this end of it.
    let isDoubtPassed = kind == .deliverNow || (kind == .handoffRequest && context.isSubAgentDoubtPassed) || isCodexSubAgentDoubtLetGo(now: now)
    if provider == .codex, let hold = codexSubAgents.hold, !(isDoubtPassed && hold == .codexSubAgentUnclear) { holds.append(hold) }
    // An empty input box answers the holds only a turn cleared before, for the rotation's handoff request and a message from
    // another agent (lane-rsafe; Codex: "same rule", M3's sibling, #86).
    if let seenAt = emptyBoxSeenAt(for: kind, in: context) {
      let settle = Self.boxSettle(for: kind)
      holds.removeAll { isAnswered($0, byEmptyBoxAt: seenAt, settle: settle, checkpoint: checkpoint, context) }
    }
    return InjectionVerdict(holds: holds)
  }

  /// What `block` holds of this write; nil when it holds nothing. That is A1's one exception (CX5, A2, A3, D4): the limit's own "continue" passes a
  /// usage limit's block, and nothing else does: only a Codex pane's `limitContinue`, with its clearance, once it is due and a reset the CLI itself reported, after
  /// the hit, has passed, on a captured limit screen that asks for what the clearance types. This machine's hit is the CLI's alone: usage's time fills only the banner, so with
  /// none here it holds. Before the first byte the box must be empty; after it the box holds this write. Every other hold of the verdict stands: a key, an overlay, a sub-agent's
  /// view, the version gate, the breaker.
  private func hold(
    for block: TurnBlock, kind: WriteKind, checkpoint: VerdictCheckpoint, now: Date, _ context: VerdictContext
  ) -> InjectionHold? {
    guard kind == .limitContinue, provider == .codex, case .usageLimit(let hit) = block.kind,
      let clearance = context.limitContinue, now >= clearance.due,
      let reset = hit.resetsAt, reset > hit.observedAt, clearance.due >= reset
    else { return block.hold }
    return limitScreenHold(clearance, checkpoint: checkpoint, context)
  }

  /// #86 I8: a limit's "continue" into a Codex pane relaunched during its wait. The pane's records start at its launch, so this machine never holds the limit;
  /// the clearance names it (`LimitContinueClearance.relaunchedLimit`). It stands for the block only on a pane nothing has happened in since its launch, and
  /// then as `hold(for:)` does: once due, for a reset the CLI itself reported after the hit, on the captured limit screen that asks for what it types (a
  /// resumed Codex redraws it), its box empty before the first byte. With no relaunched limit, or on any other pane, it holds as `noUsageLimit`. Every other
  /// hold of the verdict stands.
  private func relaunchedLimitHold(checkpoint: VerdictCheckpoint, now: Date, _ context: VerdictContext) -> InjectionHold? {
    guard provider == .codex, isUntouchedSinceLaunch, let clearance = context.limitContinue, let hit = clearance.relaunchedLimit,
      hit.subscription.provider == .codex, now >= clearance.due, let reset = hit.resetsAt, reset > hit.observedAt, clearance.due >= reset
    else { return .noUsageLimit }
    return limitScreenHold(clearance, checkpoint: checkpoint, context)
  }

  /// Nothing has happened in this pane since its CLI started: no record (a resumed Codex writes none before its first prompt), no prompt, no turn, no key, no
  /// draft. An owner's key in the relaunched pane — an Esc that leaves a goal paused, which the screen can't tell from the goal's limit — holds for good (#86 I8).
  private var isUntouchedSinceLaunch: Bool {
    guard case .notStarted = phase else { return false }
    return lastPromptSubmittedAt == nil && lastCleanTurnEndAt == nil && openTurnStartedAt == nil && lastUserInputAt == nil && drafts.pendingSince == nil
  }

  /// Whether the captured limit screen asks for what `clearance` types, its box empty before the first byte (CX5, D4); nil when it does.
  private func limitScreenHold(_ clearance: LimitContinueClearance, checkpoint: VerdictCheckpoint, _ context: VerdictContext) -> InjectionHold? {
    guard let reading = context.codexLimitScreen, let shows = reading.resume else {
      return context.codexLimitScreen == .goalPausedByOwner ? .limitGoalPausedByOwner : .limitScreenNotCaptured
    }
    guard shows == clearance.resume else { return .limitScreenChanged }
    return checkpoint != .beforePaste || reading.isBoxIdle ? nil : .limitBoxHasText
  }

  /// The write kinds that may stand on a look at an empty input box (lane-rsafe; Codex too, CX7): the rotation's handoff
  /// request (headed QA 2026-10-14: an idle pane after a Relaunch, or after an erased draft, waited for the owner's
  /// next prompt), and a message from another agent (Chase 2026-10-15: "Yes, same rule"). Not "Continue": it goes
  /// into a successor after its readiness turn, so never before a first turn, and a key typed there since says the
  /// owner is at that pane — it starts the agent's work, so it waits for the owner as before. Not Deliver Now: it
  /// skips the typing rule, so on a fresh pane the look would be all that guards it — after ← or Esc it would type
  /// into whatever that key picked (an agent row in Claude's list), on the owner's click. Its first-turn hold stays
  /// (review-rsafe LOW-1).
  static let emptyBoxKinds: Set<WriteKind> = [.handoffRequest, .message]
  /// The writes an answered Enter holds no more (`DraftTracker.answerEnter`).
  static let answeredEnterKinds: Set<WriteKind> = emptyBoxKinds.union([.continuePrompt, .limitContinue])

  /// A message's settle (corc's call, 2026-10-18): the owner who just erased a draft, or whose relaunched box just
  /// drew, is likely to type again, and a message is not time-critical.
  public static let messageBoxSettleSeconds: TimeInterval = 3

  /// How long before a look began the newest key, and the session's fresh start, must have come for `kind` to stand
  /// on it. The handoff request: its keys `DraftTracker.boxSettleSeconds` (what a key needs to be drawn), its start
  /// none — the look must only come after it. A message: `messageBoxSettleSeconds` for both.
  static func boxSettle(for kind: WriteKind) -> (afterKey: TimeInterval, afterStart: TimeInterval) {
    kind == .message ? (messageBoxSettleSeconds, messageBoxSettleSeconds) : (DraftTracker.boxSettleSeconds, 0)
  }

  /// When a look found the input box empty, if this write may stand on it (`emptyBoxKinds`). The box shows
  /// empty while a turn works too, so the look answers only what the signals already call "between turns"
  /// (`isAnswered`). A Codex pane's look is empty only on a positive read of its idle main box (`ClaudeBoxLook(codexOn:)`).
  private func emptyBoxSeenAt(for kind: WriteKind, in context: VerdictContext) -> Date? {
    guard Self.emptyBoxKinds.contains(kind), let look = context.claudeBox, look.box == .empty else {
      return nil
    }
    return look.at
  }

  /// Whether a look that began at `seenAt` and found the input box empty answers `hold`:
  /// - `firstTurnPending` at a fresh start with nothing since — a launch, or the resume of a Relaunch (a new
  ///   generation): the start line came, so the folder's trust was answered (V1h: no hook runs before it), and
  ///   after it the screen showed the box Claude draws at its own prompt, never a dialog's, where an Enter could be
  ///   "No, exit" (corc4). Before any start line (`notStarted`) nothing says a session runs: it stands.
  /// - `userTyping` and `userDraft` when the owner left typed text alone and erased it before the look
  ///   (`DraftTracker.isErased`). An unseen Enter, and any other key since the last prompt, stand.
  /// - On Codex alone, `unseenEnter`, and `userTyping` and `userDraft` when every key that isn't a text edit went to a `/side` box, once the box has stood idle since the newest key's
  ///   settle (`isAnsweredByCodexIdleBox`). This look alone leaves a key on anything else its hold. A look that has stood the strictest settle answers that too, for good (`notingBoxLook`, CX8g). Claude keeps them all.
  /// No capture yet shows a dialog Claude draws on the alternate screen after its start line; the look's rule —
  /// one row between the rules, the plain mark alone, the caret right after it — rejects every selection dialog
  /// captured so far, where the selected answer is text after the mark (review-rsafe LOW-3,
  /// `ClaudeIdlePromptScreenTests`).
  /// `settle`: the write kind's (`boxSettle(for:)`).
  private func isAnswered(
    _ hold: InjectionHold, byEmptyBoxAt seenAt: Date, settle: (afterKey: TimeInterval, afterStart: TimeInterval),
    checkpoint: VerdictCheckpoint, _ context: VerdictContext
  ) -> Bool {
    switch hold {
    case .firstTurnPending:
      // A fresh Codex writes no record before its first prompt (C0b-1), so it has no start line to stand after: the look alone says
      // the trust dialog is gone. Before the first byte the box must have stood that long with no output; past it, the echo is output,
      // and every later check stands on the look the first byte was decided on.
      if provider == .codex, case .notStarted = phase {
        return checkpoint != .beforePaste || context.terminal.isQuiet(for: settle.afterStart, now: seenAt)
      }
      guard case .ready(let since, .none) = phase else { return false }
      return seenAt >= since.addingTimeInterval(settle.afterStart)
    case .userTyping, .userDraft, .unseenEnter:
      let isBoxQuiet = checkpoint != .beforePaste || context.terminal.isQuiet(for: settle.afterKey, now: seenAt)
      return isUnsentInputAnswered(hold == .unseenEnter ? .unseenEnter : .draft, byEmptyBoxAt: seenAt, settle: settle, isBoxQuiet: isBoxQuiet)
    default:
      return false
    }
  }

  /// The one rule, for the verdict's holds and for the rotation's look (`unsentInput`): whether a look that found the input box empty says that what is unsent
  /// is no longer there. If they differ, a rotation starts on the verdict and stops on the look, and says the owner typed (CX8's review, F1).
  private func isUnsentInputAnswered(
    _ kind: UnsentInput, byEmptyBoxAt seenAt: Date, settle: (afterKey: TimeInterval, afterStart: TimeInterval), isBoxQuiet: Bool
  ) -> Bool {
    switch kind {
    case .draft:
      if drafts.isErased(seenEmptyAt: seenAt, settle: settle.afterKey) { return true }
      return drafts.isOnlySideBoxKeysUnsent && isAnsweredByCodexIdleBox(seenAt: seenAt, settle: settle, isBoxQuiet: isBoxQuiet)
    case .unseenEnter:
      return isAnsweredByCodexIdleBox(seenAt: seenAt, settle: settle, isBoxQuiet: isBoxQuiet)
    }
  }

  /// Codex only: its idle main box, standing since the newest key's settle, says that input left nothing waiting: the trust dialog's Enter, or `/side` and the ^c that closes it (#87,
  /// codex-live-recheck-2026-11-03, codex-live-m3-2026-11-03). A `/side` box, a picker and a Working row are not that box, so they keep the hold. So does a turn that has begun: it
  /// draws, so nothing stood quiet. So does an Enter still in its window: its prompt may yet come.
  private func isAnsweredByCodexIdleBox(
    seenAt: Date, settle: (afterKey: TimeInterval, afterStart: TimeInterval), isBoxQuiet: Bool
  ) -> Bool {
    guard provider == .codex, !drafts.hasEnterInItsWindow(asOf: seenAt), let since = drafts.pendingSince,
      since.addingTimeInterval(settle.afterKey) <= seenAt
    else { return false }
    return isBoxQuiet
  }

  /// Rule 4's output term: the PTY printed nothing visible for `quietOutputSeconds` (the byte rule) — or, for Claude
  /// only, its lead rows stood still that long at a proven bottom of its flow, drawn through the newest frame read (the
  /// region rule, cl5b, CT-176). A lead at its prompt whose teammates work keeps printing their ticker under its box
  /// (V1o F1); the byte rule never reads it quiet, the region rule does. The region rule loosens this term only: every
  /// lifecycle hold — a turn the hooks know runs (V1o I80), a teammate's report due — and every other rule stands.
  private func isOutputQuiet(_ context: VerdictContext, now: Date) -> Bool {
    if context.terminal.isQuiet(for: Self.quietOutputSeconds, now: now) { return true }
    guard provider == .claude, let region = context.leadRegion else { return false }
    return region.isQuiet(for: Self.quietOutputSeconds, now: now, readThrough: context.terminal.lastFrameSequence)
  }

  /// Rule 4's hold, in the scrolled-up words (CT-176) when a Claude lead's proof of the bottom was dropped by Claude's
  /// scrolled marker and not taken again (`LeadRegionReading.isScrolledUp`): a message's, the handoff request's. Continue keeps today's. The hold itself never depends on this.
  private func outputHold(for kind: WriteKind, _ context: VerdictContext) -> InjectionHold {
    guard provider == .claude, context.leadRegion?.isScrolledUp == true else { return .recentOutput }
    switch kind {
    case .handoffRequest: return .leadScrolledUpForHandoff
    case .continuePrompt, .limitContinue: return .recentOutput
    case .message, .deliverNow: return .leadScrolledUp
    }
  }

  private var lifecycleHolds: [InjectionHold] {
    var holds: [InjectionHold] = []
    switch phase {
    case .notStarted: holds.append(.firstTurnPending)
    case .working(let since):
      holds.append(isInterrupted(since: since) ? .turnInterrupted : .agentWorking)
    case .dialog(let since, let isPermission):
      // Esc on a prompt interrupts the turn and brings no `Stop`: name the keystroke, keep holding. A Codex overlay is read from
      // its screen, so keys at it say nothing of that: it still shows.
      let isClaudeInterrupted = provider == .claude && isInterrupted(since: since)
      holds.append(isClaudeInterrupted ? .turnInterrupted : isPermission ? .permissionPrompt : .elicitationDialog)
    case .compacting: holds.append(.compacting)
    case .compacted: holds.append(.compactionUnconfirmed)
    case .restarted: holds.append(.sessionRestarted)
    case .exited: holds.append(.sessionEnded)
    case .ready:
      // corc4's M6 ruling: a fresh session start alone never allows a write. It is unverified whether
      // Claude sends `SessionStart(startup)` before its trust dialog is accepted, and Enter there is
      // "No, exit". The generation's first prompt or first clean turn end proves the prompt is up.
      if lastCleanTurnEndAt == nil, lastPromptSubmittedAt == nil { holds.append(.firstTurnPending) }
    case .failed: break  // a failed turn holds through `block`
    case .interrupted: holds.append(.turnInterrupted)
    }
    // A sub-agent's permission prompt shows in this pane too: an Enter would answer it (C0).
    if subAgents.hasOpenPermissionRequest {
      let hold: InjectionHold = subAgents.showsOnlyADialog ? .elicitationDialog : .permissionPrompt
      if !holds.contains(hold) { holds.append(hold) }
    }
    if let unrecognized { holds.append(.unrecognizedSignal(unrecognized.reason)) }
    // A teammate's report is due: the lead turn it starts has no hook before it (cl5a). Every write kind, every
    // checkpoint: an Enter then would send the write into that turn.
    if reportDue != nil { holds.append(.teammateReportDue) }
    return holds
  }

  private func isInterrupted(since: Date) -> Bool {
    lastUserInputAt.map { $0 > since } ?? false
  }

  /// Whether the owner's own unsent text stands in the input box now: the draft holds a message waits on
  /// (`userTyping`, `userDraft`). Deliver Now types over it, and starts its message on its own line.
  func hasOwnerDraft(now: Date) -> Bool {
    switch userInputHold(for: .message, now: now) {
    case .userTyping, .userDraft: true
    default: false
    }
  }

  private func userInputHold(for kind: WriteKind, now: Date) -> InjectionHold? {
    guard let pending = drafts.pending(asOf: now) else { return nil }
    if pending.kind == .unseenEnter {
      // Answered for good (only ever on Codex). Every automatic write honors it (CX8e): `/status` in the evening, then a usage limit overnight, must not stall on that Enter. One not yet answered holds them all.
      return Self.answeredEnterKinds.contains(kind) && drafts.isEnterAnswered(since: pending.since) ? nil : .unseenEnter
    }
    // Text a settled look read gone: for the kinds that stand on a look. A key at a pane about to get Continue still says the owner is there.
    if Self.emptyBoxKinds.contains(kind), drafts.isAnswered(since: pending.since) { return nil }
    if case .ready(let since, _) = phase, pending.since < since { return .userDraft }
    return .userTyping
  }
}
