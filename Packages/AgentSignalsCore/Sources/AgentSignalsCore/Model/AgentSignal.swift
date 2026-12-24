import Foundation
import SessionAllocation

/// One fact about a live agent process, from any source (Claude hooks, a Claude transcript, a Codex
/// rollout), stamped with the generation it belongs to and the time it happened. Provider-neutral:
/// `AgentInputStateMachine` folds these into an input state. `generation` is the raw `Generation`
/// value (AgentStateCore).
public struct AgentSignal: Sendable, Equatable {
  public let generation: UInt64
  /// When the line or record was written. Every rule of the pane's state goes by it, as before lane-mark8.
  public let at: Date
  public let kind: Kind
  /// When the Claude hook run that wrote this signal began: the kernel's start time of Corc's helper, which Claude starts in one batch with the owner's own hooks of the same event
  /// (lane-mark8 item 1). nil for any other source, and for a line a helper wrote before lane-mark8. On a loaded Mac the helper can write its line a second or more after it was
  /// born, so only this tells when the event happened. The turn windows go by it (`windowAt`); nothing else does.
  public let bornAt: Date?
  /// The Claude tool call a `PreToolUse` or `PostToolUse` line is of, the pane's own or an agent's (its `tool_use_id`, lane-mark9 item 1): the turn windows pair a call's two lines by
  /// it, so a call that never got its `PostToolUse` (a denied call, a failed one) is never ended by another call's. nil for any other signal, and for a line with none: an older helper
  /// wrote it, or Claude sent none (the self-check says so). Those lines pair by count. Nothing but the windows reads it.
  public let toolUseID: String?
  /// A Codex rollout record's own file and terminating newline. Nil for hooks,
  /// transcripts, synthetic signals, and callers without a tailed source.
  public let rolloutSource: JSONLSourceBoundary?

  public init(generation: UInt64, at: Date, kind: Kind, bornAt: Date? = nil, toolUseID: String? = nil,
    rolloutSource: JSONLSourceBoundary? = nil) {
    self.generation = generation
    self.at = at
    self.kind = kind
    self.bornAt = bornAt
    self.toolUseID = toolUseID
    self.rolloutSource = rolloutSource
  }

  /// When the turn windows place this signal (`AgentTurnWindows`): when its hook run was born, or when it was written for a signal with no such time.
  public var windowAt: Date { bornAt ?? at }

  /// The same signal of another kind: its times and its tool call stay.
  public func with(kind: Kind) -> AgentSignal {
    AgentSignal(generation: generation, at: at, kind: kind, bornAt: bornAt, toolUseID: toolUseID,
      rolloutSource: rolloutSource)
  }

  public func with(rolloutSource: JSONLSourceBoundary?) -> AgentSignal {
    AgentSignal(generation: generation, at: at, kind: kind, bornAt: bornAt, toolUseID: toolUseID,
      rolloutSource: rolloutSource)
  }

  /// This signal with a turn end's reply cut to `TurnEnd.heldReplyBytes`; any other signal as is.
  public func holdingBoundedReply() -> AgentSignal {
    guard case .turnEnded(let end) = kind else { return self }
    return with(kind: .turnEnded(end.holdingBoundedReply()))
  }

  public enum Kind: Sendable, Equatable {
    /// Claude `SessionStart`.
    case sessionStarted(SessionStartSource)
    /// Claude `UserPromptSubmit`: a prompt was submitted and a turn starts. `markers` are the
    /// Corc ids and nonces found in the prompt text (`PromptMarkers`).
    case promptSubmitted(promptID: String?, markers: [String])
    /// Claude `UserPromptSubmit` of a turn Claude started on its own: a background task finished, and
    /// Claude submitted its `<task-notification>` with no key pressed (V1h V2). A turn starts, but no one
    /// typed it: it is no prompt submission, takes no Enter and is never the owner's.
    case automaticPrompt(promptID: String?)
    /// A Claude transcript user record of a turn Claude started itself: its `turnOrigin` is not "human" (a
    /// background task's notification, V1h V2; a cron or `/loop` fire, an auto-continuation, V1j delta 1).
    /// What shows the turn starting on its own when its `UserPromptSubmit` line was lost (review-cl1b
    /// LOW-2), or when that line looked typed — a cron fire's prompt is plain text, and only its record tells.
    /// `AgentPaneSignals` passes it on when no hook line of the same prompt id was read, or when the one read
    /// looked typed. It may be read after the turn's own `Stop`: it never reopens a turn that is over.
    case automaticPromptRecorded(promptID: String?)
    /// A Claude transcript record of a lead turn a teammate started: its idle notice, or its message to the lead
    /// (`ClaudeTranscriptRecord.teammateMessage`; V1n delta 5, V1o F6). Claude runs that turn with no
    /// `UserPromptSubmit` and no hook before its `Stop`, under the running prompt's id — so a `Stop` of that id
    /// still waiting for word of its turn's end goes on into it (`ClaudeStopConfirmation`). It opens the turn
    /// unless something since its time ended or replaced it, and ends the hold of a teammate's report it answers.
    /// Not a background task's turn, and no prompt: the rotation's turn watch never takes it for one, so the
    /// handoff's two-`Stop`s rule still reads "went on" (backlog: the S4 family, item 1).
    case teammateTurnRecorded(promptID: String?)
    /// A Claude `UserPromptSubmit` that came while a turn ran, with that turn's own prompt id (V1j delta 2:
    /// `prompt_id` is per turn): a prompt typed while Claude was busy, or a background task's notification
    /// (`isAutomatic`), folded into the running turn (V1i N(b)). It starts no turn and gets no `Stop` of its
    /// own: the turn's one `Stop` and final reply may answer it. The typed one takes its Enter, as a
    /// submission does; the notification marks the turn as one Claude also works on.
    case midTurnPrompt(promptID: String?, markers: [String], isAutomatic: Bool)
    /// A Claude transcript record of a prompt folded into the running turn (`queued_command`, V1i N(b)):
    /// typed while Claude was busy, or one Claude queued itself (`isAutomatic`: a background task's
    /// notification, an auto-continuation such as a `/goal`'s "Goal set", V1l delta 2). Its own
    /// `UserPromptSubmit` already came, and no `Stop` of its own follows; the record has no prompt id to
    /// match that line, so it starts nothing and proves nothing. It tells the rotation's capture that the
    /// turn's final reply may answer this prompt, not the one that started the turn, and A9 that the agent
    /// got input: Claude's own work when `isAutomatic`, else the owner's. `isStamped`: the record had a time
    /// of its own. One with none is stamped when it was read, so it can't be placed: read late, it would look
    /// newer than a paste or a rotation that began after it went in. Nothing that goes by time takes it — no
    /// paste's Enter, no A9 — but the capture still does (review-cl1b final INFO; LOW-a's untimed completion
    /// record likewise stands in for nothing).
    case promptAbsorbed(isAutomatic: Bool, isStamped: Bool = true)
    /// A prompt on record in the CLI's own file (a Claude transcript user record, a Codex rollout
    /// user message). It does not start a turn by itself.
    case promptRecorded(markers: [String])
    /// The owner's Codex `/goal` went in (its `user.goal` item, C0b3 G1): it took the owner's Enter, as a
    /// prompt would, but no prompt is recorded and no turn starts from it.
    case goalCommand
    /// Codex `task_started`, with its `turn_id` when the record has one. `isContinuation`: Codex started
    /// it on its own — its `root_turn_id` is another turn (a goal continuation, C0b2 R5). A turn whose
    /// root is itself is told again, `isContinuation` true, when a goal's (or a daemon recovery's) own
    /// item opens it before any typed text (a resume's goal turn, an owner's `/goal` turn; C0b3 delta 1).
    case turnStarted(turnID: String? = nil, isContinuation: Bool = false)
    /// Codex `turn_aborted`: the turn was interrupted. It closes that turn and is no turn end.
    case turnAborted(turnID: String? = nil)
    /// Claude `PreToolUse`.
    case toolStarted(name: String?)
    /// Claude `PostToolUse`.
    case toolFinished(name: String?)
    /// Claude `PermissionRequest`: a permission prompt shows now.
    case permissionRequested(tool: String?)
    /// Claude `Notification`, classified by `notification_type`.
    case notice(AgentNotice)
    /// A Codex pane's screen shows a captured approval overlay (`CodexOverlayLook`, CX3, #58): Codex writes no
    /// record while it waits at one. `isPermission`: exec, patch or an MCP tool; else a form that asks a question.
    case screenDialogShown(isPermission: Bool)
    /// The overlay is gone from a Codex pane's screen.
    case screenDialogGone
    /// Claude `PreCompact`.
    case compactionStarted
    /// Claude `PostCompact` or a Codex compaction record. `postTokens` only when the record has it. `byOwner`: the
    /// CLI says the owner typed it — Claude's `trigger` "manual" (`/compact`); "auto", no word and a Codex record
    /// (which never says) are false. `isCLIsOwn`: the running turn was named as one a prompt or a goal started, so its end
    /// needn't be clean to say the compaction was the CLI's own (Codex 0.164's `turn_trigger`; a `/compact`'s turn has none: CX8).
    /// `isDuringGoal`: a goal's own turn: it makes no rotation due, then or after the goal ends (Chase's G3 refinement, 2026-11-04).
    case compactionFinished(postTokens: Int?, byOwner: Bool = false, isCLIsOwn: Bool = false, isDuringGoal: Bool = false)
    /// A clean turn end: Claude `Stop`, Codex `task_complete` without `error`.
    case turnEnded(TurnEnd)
    /// A turn that ended on an error: Claude `StopFailure` (or the main-chain transcript record of
    /// the same failure), Codex `task_complete.error`. Never a turn end (A1): it holds every
    /// automatic write until a clean turn end or a fresh session start.
    case turnFailed(TurnFailure)
    /// A usage limit reported outside a turn end (Codex `rate_limit_reached_type`; Claude's
    /// transcript API-error record with the reset time). It holds like a failed turn.
    case limitReported(UsageLimitHit)
    /// Claude `SessionEnd`. Reason `clear` (`/clear`) is a restart in the same CLI, not an exit: a new
    /// session starts 56 ms later (V1h delta 6).
    case sessionEnded(reason: String?)
    /// A lifecycle record Corc cannot read or does not know. It holds until a clean turn end.
    case unrecognized(String)
    /// A Claude hook line of a sub-agent or an in-process teammate (its stdin had `agent_id`; review-install
    /// MUST-1). It says nothing of the pane's own turn: it never starts, ends or fails one, never moves the
    /// pane's phase, and never blocks it. It only shows that sub-agents are alive (`SubAgentWatch`).
    case subAgent(SubAgentSignal)
  }
}

/// What a sub-agent or an in-process teammate of the pane's Claude session did, from a hook line with an
/// `agent_id`. Claude 2.1.296 sends four events this way (the binary's hook inputs): `PreToolUse`,
/// `PostToolUse`, `PermissionRequest` and `StopFailure`; and `TeammateIdle` and `SubagentStop`, which Corc
/// registers since cl5a (V1o: Claude 2.1.302 names the agent on every one).
public struct SubAgentSignal: Sendable, Equatable {
  /// Claude's `agent_id`; `unnamedAgent` for an agent-only event whose line named none.
  public let agentID: String
  public let event: Event
  /// Claude's `agent_type`: a teammate's is the name it was spawned with and goes by (V1o: `v1o-mate`), a
  /// sub-agent's its kind (`general-purpose`). Nil when the line named none.
  public let agentType: String?

  /// The agent of a `TeammateIdle` or `SubagentStop` line with no `agent_id` (never seen, V1o V11).
  public static let unnamedAgent = ""

  public enum Event: Sendable, Equatable {
    /// `PreToolUse`.
    case toolStarted(name: String?)
    /// `PostToolUse`.
    case toolFinished(name: String?)
    /// `PermissionRequest`: a permission prompt for the sub-agent's tool shows in the pane.
    case permissionRequested(tool: String?)
    /// `StopFailure`: the sub-agent's own request failed. Its kind is the sub-agent's — a sub-agent that
    /// overflows its own window fails one tool call, not the session.
    case failed(TurnFailure)
    /// `PostToolUse` of `SendMessage`: the agent sent a message; `to` is the recipient its tool input named (nil:
    /// none could be read). A teammate's message to the lead (`team-lead`) starts a lead turn with no hook of its
    /// own, 0.36–0.41 s later (V1o F6). Otherwise it is that tool's `toolFinished`.
    case messageSent(to: String?)
    /// `TeammateIdle`: a teammate ended its turn and went idle; the lead's idle-notice turn follows 0.12–0.31 s
    /// later, with no hook of its own (V1o F6).
    case wentIdle
    /// `SubagentStop`: a sub-agent or a teammate ended its turn. An interrupted teammate sends only this, and the
    /// lead's idle-notice turn still follows (V1o F6).
    case stopped
  }

  public init(agentID: String, event: Event, agentType: String? = nil) {
    self.agentID = agentID
    self.event = event
    self.agentType = agentType
  }
}

/// Claude `SessionStart.source`. Whether a start is fresh also depends on what came before it
/// (§3.4 rule 2): `startup`, or `resume` at launch with no turn since. `compact` fires in the middle
/// of a compaction and `clear` comes from user input.
public enum SessionStartSource: Sendable, Equatable {
  case startup
  case resume
  case clear
  case compact
  case other(String)

  public init(raw: String?) {
    switch raw {
    case "startup": self = .startup
    case "resume": self = .resume
    case "clear": self = .clear
    case "compact": self = .compact
    default: self = .other(raw ?? "")
    }
  }
}

/// Claude `Notification`, by `notification_type` (A4). Permission and elicitation dialogs hold;
/// `idle_prompt` (about 60 s after every turn) and `auth_success` change nothing. Claude's own
/// auto-continue notices are S4's `ClaudeAutoResumeNotice` (Corc never reads or passes the
/// `autoContinueAtUsageLimit` setting itself, fold A).
public enum AgentNotice: Sendable, Equatable {
  case permissionPrompt
  case elicitationDialog
  case idlePrompt
  case authSuccess
  /// `quota_auto_resume_fired` / `_stale` / `_disabled` (A2).
  case autoResume(ClaudeAutoResumeNotice)
  case other(String)

  /// The `quota_auto_resume_*` names are S4's to map (`ClaudeAutoResumeNotice.init?(notificationType:)`),
  /// so the wire names have one owner.
  public init(notificationType raw: String?) {
    switch raw {
    case "permission_prompt": self = .permissionPrompt
    case "elicitation_dialog": self = .elicitationDialog
    case "idle_prompt": self = .idlePrompt
    case "auth_success": self = .authSuccess
    default:
      if let raw, let resume = ClaudeAutoResumeNotice(notificationType: raw) {
        self = .autoResume(resume)
      } else {
        self = .other(raw ?? "")
      }
    }
  }
}

/// A clean turn end. `replyHead` is the final reply: its first 1 KB for Claude (the spool line keeps no
/// more; the whole of a reply the rotation may need is in the file `capture` names, and the transcript's
/// turn has it too), the whole reply for Codex (its rollout holds it, C0b) in
/// the event; the state machine's held copies keep a `heldReplyBytes` head;
/// `replyMarkers` are the Corc ids and nonces found in the whole reply.
public struct TurnEnd: Sendable, Equatable {
  public let promptID: String?
  /// Codex `task_complete.turn_id`: the turn it ends must be the open one (review-cxw S1).
  public let turnID: String?
  public let replyHead: String?
  public let replyLength: Int?
  public let replyMarkers: [String]
  /// Claude `Stop.background_tasks` count: the agent may start a turn of its own. Still a turn end.
  public let backgroundTaskCount: Int
  /// Claude `Stop.stop_hook_active`: a Stop hook kept this turn going after an earlier `Stop` of it (V1l R1, a
  /// `/goal` not met yet). It says nothing of this `Stop`: a hook can keep the turn going again, and the first
  /// `Stop` of such a turn says false. `AgentPaneSignals` confirms every Claude `Stop` before passing it on.
  public let isStopHookContinuation: Bool
  /// Claude `Stop`: the teammates, background sub-agents and scheduled tasks the session still has at this turn
  /// end (`background_tasks` by kind, `session_crons`). A rotation would end them (review-install S1).
  public let dependents: SessionDependents
  /// The file that keeps this Claude `Stop`'s whole reply (`ReplyCapture`); nil when the helper kept none. Only
  /// the rotation's turn watch reads it.
  public let capture: ReplyCapture.Reference?

  public init(
    promptID: String? = nil, turnID: String? = nil, replyHead: String? = nil, replyLength: Int? = nil,
    replyMarkers: [String] = [], backgroundTaskCount: Int = 0, isStopHookContinuation: Bool = false,
    dependents: SessionDependents = .none, capture: ReplyCapture.Reference? = nil
  ) {
    self.promptID = promptID
    self.turnID = turnID
    self.replyHead = replyHead
    self.replyLength = replyLength
    self.replyMarkers = replyMarkers
    self.backgroundTaskCount = backgroundTaskCount
    self.isStopHookContinuation = isStopHookContinuation
    self.dependents = dependents
    self.capture = capture
  }

  /// How much of a reply a long-lived holder (the state machine's recent signals and `.ready`) keeps.
  /// Only the rotation's capture reads a whole reply (`RotationTurnHistory`).
  public static let heldReplyBytes = 4 * 1024

  /// `reply` cut to `heldReplyBytes` UTF-8 bytes, on a character boundary.
  public static func heldHead(of reply: String) -> String {
    SignalSpool.head(reply, bytes: heldReplyBytes) ?? reply
  }

  /// This end with its reply cut to `heldReplyBytes`. `replyLength` stays, so a cut head still reads as
  /// partial (`replyLength` above the head's byte count), and a reply stays present or absent.
  public func holdingBoundedReply() -> TurnEnd {
    guard let replyHead, replyHead.utf8.count > Self.heldReplyBytes else { return self }
    return TurnEnd(
      promptID: promptID, turnID: turnID, replyHead: Self.heldHead(of: replyHead),
      replyLength: replyLength, replyMarkers: replyMarkers, backgroundTaskCount: backgroundTaskCount,
      dependents: dependents)
  }
}

/// A turn that ended on an error (§3.4 failed-turn table, I31). The error word picks the kind; an
/// error Corc cannot classify is `other` — `turnFailed`, fail closed.
public struct TurnFailure: Sendable, Equatable {
  /// The CLI's own error word: Claude `StopFailure.error` (`rate_limit`, `invalid_request`,
  /// `overloaded`, …), Codex `codex_error_info` (`usage_limit_exceeded`, `other`, …).
  public let error: String
  public let kind: Kind
  /// The CLI's own sentence for it, when its record has one (Codex's `error.message`): a word it renamed can still name a limit here (CX5, N6). Nothing but that look reads it.
  public let message: String?
  /// Codex's `task_complete.turn_id`, when present. Claude failures have no turn id.
  public let turnID: String?

  public enum Kind: Sendable, Equatable {
    /// → `limitBlocked`: Claude `rate_limit`, Codex `usage_limit_exceeded`.
    case usageLimit(UsageLimitHit)
    /// → `contextExhausted`: Claude `invalid_request` AND text starting "Prompt is too long", both
    /// required, main chain only (R-C8). Codex `context_window_exceeded` joins after C0b.
    case contextExhausted(ContextExhaustion)
    /// → `turnFailed`: everything else.
    case other
  }

  public init(error: String, kind: Kind, message: String? = nil, turnID: String? = nil) {
    self.error = error
    self.kind = kind
    self.message = message
    self.turnID = turnID
  }
}

/// A session whose context is full (fold B, R-C8): every later prompt fails the same way until a
/// manual `/compact` or a new session. Token counts only when the CLI reported them.
public struct ContextExhaustion: Sendable, Equatable {
  public enum Source: Sendable, Equatable {
    /// The turn failed with "Prompt is too long" (`StopFailure` or its main-chain record).
    case failedTurn
    /// An exact status-line reading met or passed the window (final #2).
    case reading
  }

  public let source: Source
  /// The request size and the limit, from `errorDetails` ("prompt is too long: N tokens > M") or
  /// from the reading's own tokens and window.
  public let requestTokens: Int?
  public let limitTokens: Int?

  public init(source: Source, requestTokens: Int? = nil, limitTokens: Int? = nil) {
    self.source = source
    self.requestTokens = requestTokens
    self.limitTokens = limitTokens
  }

  /// The text every "Prompt is too long" failure starts with (Claude 2.1.293 may append
  /// "· the request is ~N tokens (limit M) …").
  public static let claudeTextPrefix = "Prompt is too long"

  /// R-C8: `invalid_request` alone is ambiguous; the text prefix is always required too.
  static func isClaudeOverflow(error: String?, text: String?) -> Bool {
    error == "invalid_request" && (text?.hasPrefix(claudeTextPrefix) ?? false)
  }

  /// "prompt is too long: 1012345 tokens > 1000000 …" → (1012345, 1000000). The pattern is the
  /// 2.1.293 binary's; the exact API text is OWED until a natural hit.
  static func tokenCounts(fromErrorDetails details: String?) -> (request: Int, limit: Int)? {
    guard let details,
      let match = details.firstMatch(of: /(?i)prompt is too long[^0-9]*(\d+)\s*tokens?\s*>\s*(\d+)/),
      let request = Int(match.1), let limit = Int(match.2)
    else { return nil }
    return (request, limit)
  }
}
