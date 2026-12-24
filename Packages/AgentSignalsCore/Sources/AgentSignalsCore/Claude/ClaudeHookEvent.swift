import Foundation
import SessionAllocation

/// One Claude hook run, read back from a spool line (§3.3 table, A4, S1 #3).
public struct ClaudeHookEvent: Sendable, Equatable {
  public let generation: UInt64
  /// When Corc's helper wrote the line.
  public let at: Date
  /// When Corc's helper was born, by the kernel (`born`, lane-mark8 item 1): Claude starts it in one batch with the owner's own hooks of the event, and on a loaded Mac it can write
  /// its line a second or more later. nil on a line an older helper wrote, or with a time that can't be the helper's own birth (`bornAt(_:writtenAt:)`).
  public let bornAt: Date?
  /// `hook_event_name` as Claude wrote it.
  public let name: String
  public let kind: Kind
  public let sessionID: String?
  public let transcriptPath: String?
  public let promptID: String?
  /// The sub-agent or in-process teammate the run happened in (`agent_id`): Claude 2.1.296 fires the session's
  /// hooks for those too, with the main session's id, transcript path and prompt id (review-install MUST-1).
  /// nil for the pane's own main chain: no key, null or "".
  public let agentID: String?
  /// The session's permission mode as the hook saw it (`permission_mode`: on a prompt, a tool call, a `Stop`; not
  /// on every event). A rotation's fresh session keeps it (Chase's Q119).
  public let permissionMode: String?
  /// A `SendMessage`'s recipient, as its tool input named it (`message_to`); nil for any other line, or none read.
  public let messageRecipient: String?
  /// The agent's `agent_type` on an agent's line: a teammate's name, a sub-agent's kind. Nil for the main chain.
  public let agentType: String?
  /// C0-observed fields this run lacked (`ClaudeHookProjection.eventFields`); the self-check reads it.
  public let missingFields: [String]
  /// The tool call a `PreToolUse` or `PostToolUse` run is of (`tool_use_id`, lane-mark9 item 1): Claude sends it on both since C0 (2.1.293) and through 2.1.310's re-check. nil on a
  /// line an older helper wrote, and when Claude sent none: such a line pairs by count (`AgentSignal.toolUseID`).
  public let toolUseID: String?

  public enum Kind: Sendable, Equatable {
    case sessionStart(SessionStartSource)
    case userPromptSubmit(markers: [String])
    /// A `UserPromptSubmit` Claude made itself: a background task's `<task-notification>` (V1h V2).
    case automaticPromptSubmit
    case preToolUse(tool: String?)
    case postToolUse(tool: String?)
    case permissionRequest(tool: String?)
    case notification(AgentNotice)
    case preCompact(trigger: String?)
    case postCompact(trigger: String?)
    case stop(TurnEnd)
    case stopFailure(TurnFailure)
    case sessionEnd(reason: String?)
    /// `TeammateIdle`: an in-process teammate ended its turn and goes idle (V1n, V1o). Only ever an agent's.
    case teammateIdle
    /// `SubagentStop`: a sub-agent or a teammate ended its turn — an interrupted teammate sends only this (V1o F6).
    /// Only ever an agent's.
    case subagentStop
    /// An event name Corc does not know.
    case unknown(String)
    /// The helper could not read the hook's stdin.
    case unreadable
  }

  /// `subscription` is the account the pane runs on: a usage-limit failure names it.
  init(generation: UInt64, at: Date, fields: [String: JSONValue], subscription: Subscription) {
    let text = { (key: String) in fields[key]?.stringValue }
    let name = text("event") ?? ""
    self.generation = generation
    self.at = at
    self.bornAt = Self.bornAt(fields["born"], writtenAt: at)
    self.name = name
    self.sessionID = text("session_id")
    self.transcriptPath = text("transcript_path")
    self.promptID = text("prompt_id")
    self.permissionMode = text("permission_mode")
    self.messageRecipient = text("message_to")
    self.agentType = text("agent_type")
    self.toolUseID = text("tool_use_id")
    self.missingFields = fields["missing"].flatMap(Self.strings) ?? []
    let agent = Self.agentID(fields[Self.agentIDKey])
    self.agentID = agent.id
    // An agent id that is no string can't say whose event this is: unreadable (fail closed).
    if fields["unreadable"] == .bool(true) || !agent.isReadable {
      self.kind = .unreadable
      return
    }
    let markers = { (key: String) in fields[key].flatMap(Self.strings) ?? [] }
    switch name {
    case "SessionStart": kind = .sessionStart(SessionStartSource(raw: text("source")))
    case "UserPromptSubmit":
      kind = text("origin") == ClaudeHookProjection.taskNotificationOrigin
        ? .automaticPromptSubmit : .userPromptSubmit(markers: markers("prompt_markers"))
    case "PreToolUse": kind = .preToolUse(tool: text("tool_name"))
    case "PostToolUse": kind = .postToolUse(tool: text("tool_name"))
    case "PermissionRequest": kind = .permissionRequest(tool: text("tool_name"))
    case "Notification": kind = .notification(AgentNotice(notificationType: text("notification_type")))
    case "PreCompact": kind = .preCompact(trigger: text("trigger"))
    case "PostCompact": kind = .postCompact(trigger: text("trigger"))
    case "Stop":
      kind = .stop(
        TurnEnd(
          promptID: text("prompt_id"), replyHead: text("reply_head"),
          replyLength: fields["reply_length"]?.numberValue.flatMap { Int(exactly: $0) },
          replyMarkers: markers("reply_markers"),
          backgroundTaskCount: fields["background_tasks"]?.numberValue.flatMap { Int(exactly: $0) } ?? 0,
          isStopHookContinuation: fields["stop_hook_active"] == .bool(true), dependents: Self.dependents(fields),
          capture: ReplyCapture.Reference(file: text("reply_file"), digest: text("reply_sha256"))))
    case "StopFailure":
      kind = .stopFailure(
        Self.failure(
          error: text("error"), reply: text("reply_head"),
          tokens: fields["request_tokens"]?.numberValue.flatMap { Int(exactly: $0) },
          limit: fields["limit_tokens"]?.numberValue.flatMap { Int(exactly: $0) }, subscription: subscription, at: at))
    case "SessionEnd": kind = .sessionEnd(reason: text("reason"))
    case "TeammateIdle": kind = .teammateIdle
    case "SubagentStop": kind = .subagentStop
    default: kind = .unknown(name)
    }
  }

  static let agentIDKey = "agent_id"

  /// A line's `born`: a time no later than the line was written, however long before it (lane-mark12 item 4, review-mark3 R5-6). A Mac that sleeps between the batch's fork and
  /// the helper's write writes the line hours after its birth: born is the kernel's start time, in the same frame as the owner's hooks born with it, so it still places them. A
  /// later value, or one that is no number, is no birth Corc can use: the line is placed by when it was written, as before (fail closed: the margins were set for that).
  static func bornAt(_ value: JSONValue?, writtenAt at: Date) -> Date? {
    guard let seconds = value?.numberValue, seconds.isFinite else { return nil }
    let born = Date(timeIntervalSince1970: seconds)
    guard born <= at else { return nil }
    return born
  }

  /// The spool line's `agent_id`: no key, null and "" are the main chain; a value that is no string is not
  /// readable.
  private static func agentID(_ value: JSONValue?) -> (id: String?, isReadable: Bool) {
    switch value {
    case nil, .null?: (nil, true)
    case .string(let id)?: (id.isEmpty ? nil : id, true)
    default: (nil, false)
    }
  }

  /// The provider-neutral signal. A `SessionStart` with no `source`, an event name Corc does not
  /// know and stdin the helper could not read become `unrecognized` (fail closed). A `Stop` is a turn
  /// end even when its reply is missing: the reply is content, not the turn end. A line with an agent id is
  /// a sub-agent's (`subAgentKind`): never a signal of the pane's own turn. So is a `TeammateIdle` or
  /// `SubagentStop` with none: only an agent sends those, and Claude 2.1.302 always names it (V1o V11). One that
  /// names none is an agent Corc can't name (`SubAgentSignal.unnamedAgent`) — never the pane's own, never
  /// unrecognized: it holds no longer than an agent's own line does (cl5a).
  public var signal: AgentSignal {
    AgentSignal(
      generation: generation, at: at, kind: (agentID ?? agentOnlyEvent).map(subAgentKind) ?? signalKind, bornAt: bornAt, toolUseID: isToolCallEdge ? toolUseID : nil)
  }

  /// A `PreToolUse` or `PostToolUse`: one edge of a tool call.
  private var isToolCallEdge: Bool {
    switch kind {
    case .preToolUse, .postToolUse: true
    default: false
    }
  }

  /// The line is a sub-agent's or a teammate's: it has an agent id, or it is an event only an agent sends.
  public var isAgentScoped: Bool { agentID != nil || agentOnlyEvent != nil }

  /// The events Claude runs the owner's own hooks of too, in one batch with Corc's helper, and that come with no tool call (lane-mark8 item 2 step 5). `PreToolUse`, `PostToolUse` and
  /// `PermissionRequest` are left out: they come inside the tool call they are of, and the agent's tool process is born there.
  public static let hookBatchEvents: Set<String> = Set(AgentTurnWindows.HookStamp.Event.allCases.map(\.rawValue))

  /// This line is of one of `hookBatchEvents`, by its name: also one Corc could not read, since its helper was still born with the batch.
  public var isHookBatch: Bool { Self.hookBatchEvents.contains(name) }

  /// Whose event this was, for its hook stamp: the agent's id, an agent-only event's unnamed agent, or nil for the pane's own main chain.
  public var stampAgent: String? { agentID ?? agentOnlyEvent }

  /// `SubAgentSignal.unnamedAgent` for an event only an agent sends; nil for any other.
  private var agentOnlyEvent: String? {
    switch kind {
    case .teammateIdle, .subagentStop: SubAgentSignal.unnamedAgent
    default: nil
    }
  }

  /// The signal of a line that happened inside sub-agent `agentID` (review-install MUST-1). Claude 2.1.296
  /// sends `PreToolUse`, `PostToolUse`, `PermissionRequest` and `StopFailure` this way; each is that
  /// sub-agent's, never the pane's own turn — and so are `TeammateIdle` and `SubagentStop`, once Corc
  /// registers them (cl5a), and a `PostToolUse` of `SendMessage`, which says whom it sent to. Any other event with
  /// an agent id is one Corc does not expect there, so it can't say what it means for the pane:
  /// `unrecognized` (fail closed) — never a turn end, a prompt, a session start or end, or a compaction of the
  /// pane. Stdin the helper could not read stays unreadable.
  private func subAgentKind(_ agentID: String) -> AgentSignal.Kind {
    let event: SubAgentSignal.Event
    switch kind {
    case .preToolUse(let tool): event = .toolStarted(name: tool)
    case .postToolUse(let tool):
      event = tool == ClaudeHookProjection.sendMessageTool ? .messageSent(to: messageRecipient) : .toolFinished(name: tool)
    case .permissionRequest(let tool): event = .permissionRequested(tool: tool)
    case .stopFailure(let failure): event = .failed(failure)
    case .teammateIdle: event = .wentIdle
    case .subagentStop: event = .stopped
    case .unreadable: return signalKind
    case .sessionStart, .userPromptSubmit, .automaticPromptSubmit, .notification, .preCompact, .postCompact, .stop,
      .sessionEnd, .unknown:
      return .unrecognized("Claude sent \(name.isEmpty ? "a hook event" : "a \(name) hook event") for a sub-agent, which Corc does not expect.")
    }
    return .subAgent(SubAgentSignal(agentID: agentID, event: event, agentType: agentType))
  }

  private var signalKind: AgentSignal.Kind {
    switch kind {
    case .sessionStart(let source):
      missingFields.contains("source") ? .unrecognized("Claude's SessionStart had no source.") : .sessionStarted(source)
    case .userPromptSubmit(let markers): .promptSubmitted(promptID: promptID, markers: markers)
    case .automaticPromptSubmit: .automaticPrompt(promptID: promptID)
    case .preToolUse(let tool): .toolStarted(name: tool)
    case .postToolUse(let tool): .toolFinished(name: tool)
    case .permissionRequest(let tool): .permissionRequested(tool: tool)
    case .notification(let notice): .notice(notice)
    case .preCompact: .compactionStarted
    case .postCompact(let trigger):
      .compactionFinished(postTokens: nil, byOwner: trigger == AgentPaneSignals.manualCompactionTrigger)
    case .stop(let end): .turnEnded(end)
    case .stopFailure(let failure): .turnFailed(failure)
    case .sessionEnd(let reason): .sessionEnded(reason: reason)
    // Only ever an agent's: `signal` reads these through `subAgentKind`.
    case .teammateIdle: .subAgent(SubAgentSignal(agentID: SubAgentSignal.unnamedAgent, event: .wentIdle))
    case .subagentStop: .subAgent(SubAgentSignal(agentID: SubAgentSignal.unnamedAgent, event: .stopped))
    case .unknown(let name): .unrecognized("Claude sent an unknown hook event (\(name.isEmpty ? "no name" : name)).")
    case .unreadable: .unrecognized("Claude's \(name.isEmpty ? "hook" : name) data could not be read.")
    }
  }

  /// `StopFailure.error` picks the kind (§3.4 failed-turn table, I31): `rate_limit` is a usage limit
  /// (its reset time is not in the hook; the transcript's API-error record carries it);
  /// `invalid_request` with a reply starting "Prompt is too long" is a full context (both required,
  /// R-C8); anything else — an unknown word too — is a failed turn.
  static func failure(
    error: String?, reply: String?, tokens: Int? = nil, limit: Int? = nil, subscription: Subscription, at: Date
  ) -> TurnFailure {
    let word = error ?? "unknown"
    if word == "rate_limit" {
      let hit = UsageLimitHit(subscription: subscription, window: .unknown, resetsAt: nil, observedAt: at)
      return TurnFailure(error: word, kind: .usageLimit(hit))
    }
    if ContextExhaustion.isClaudeOverflow(error: word, text: reply) {
      return TurnFailure(
        error: word, kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: tokens, limitTokens: limit)))
    }
    return TurnFailure(error: word, kind: .other)
  }

  /// A `Stop` line's teammates, sub-agents, other background tasks and scheduled tasks. A count that is no
  /// whole number, and tasks the line counts but names no kind for — a line an older helper wrote — are
  /// background tasks too: Corc can't read them, so they hold (fail closed). Only a shell is none.
  static func dependents(_ fields: [String: JSONValue]) -> SessionDependents {
    var unreadable = 0
    let count = { (key: String) -> Int in
      guard let value = fields[key], value != .null else { return 0 }
      guard let number = value.numberValue, let whole = Int(exactly: number), whole >= 0 else {
        unreadable += 1
        return 0
      }
      return whole
    }
    let teammates = count("background_teammates")
    let subAgents = count("background_subagents")
    let shells = count("background_shells")
    let others = count("background_other")
    let total = count("background_tasks")
    let crons = count("session_crons")
    let unnamed = max(0, total - teammates - subAgents - shells - others)
    return SessionDependents(
      teammates: teammates, subAgents: subAgents, backgroundTasks: others + unnamed + unreadable, scheduledTasks: crons)
  }

  private static func strings(_ value: JSONValue) -> [String]? {
    guard case .array(let items) = value else { return nil }
    return items.compactMap(\.stringValue)
  }
}
