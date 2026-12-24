import Foundation
import SessionAllocation

/// One line of a Codex rollout (`<CODEX_HOME>/sessions/…/rollout-*.jsonl`), as Corc reads it
/// (S1 #4).
///
/// The C0b live probe (codex-cli 0.157.1, 2026-10-08, under `--no-daemon`) proved the turn records:
/// `session_meta`, `task_started`, `task_complete` with `last_agent_message`, `token_count`, and the
/// user and assistant messages, each flushed as it happens, `task_complete` last (delta 10). The C0b2
/// re-probe (0.161.0) proved `turn_aborted` (Esc, delta 3) and saw a manual `/compact` turn: a top-level
/// `compacted`, then `task_complete` with a null reply (delta 5). Still unproven, so `isProvisional`:
/// compaction (the size after it was never read live), a `task_complete` with an error, and a limit
/// report.
/// Records 0.157.1 added (`item_completed`, `thread_settings_applied`, …) are `.other` and ignored. Codex
/// writes stay behind their own gate (A20). Named apart from UsageCore's `CodexRolloutParser` (rate
/// limits only) so an App file can import both packages.
public enum CodexRolloutRecordParser {
  public static func parse(line: Data) -> CodexRolloutLine {
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: line) else {
      return CodexRolloutLine(at: nil, record: .malformed("A rollout line is not JSON."))
    }
    let at = SignalTime.isoDate(fields["timestamp"]?.stringValue)
    guard let type = fields["type"]?.stringValue else {
      return CodexRolloutLine(at: at, record: .malformed("A rollout record has no type."))
    }
    let payload = fields["payload"]
    let missing = missingFields(type: type, payload: payload)
    let record: CodexRolloutRecord
    switch type {
    case "session_meta":
      record = .sessionMeta(
        cliVersion: payload?["cli_version"]?.stringValue, threadID: payload?["id"]?.stringValue,
        forkedFromID: payload?["forked_from_id"]?.stringValue, cwd: payload?["cwd"]?.stringValue)
    case "event_msg": record = event(payload)
    case "response_item": record = responseItem(payload)
    case "compacted": record = .compacted
    default: record = .other(type: type)
    }
    let life = record == .subAgentThread ? CodexSubAgentLife.of(fields) : nil
    return CodexRolloutLine(
      at: at, record: record, missingFields: missing, subAgentLife: life,
      turnContext: type == "turn_context" ? CodexSessionSettings(turnContext: payload) : nil,
      turnTrigger: CodexTurnTrigger(taskStarted: payload), toolCall: CodexToolCallEdge(type: type, payload: payload))
  }

  /// The fields Corc reads of each lifecycle record, by its name, as every real record of 0.157 to 0.164 has them (CX1's
  /// fixtures, CX6): the key is there, null or not. `task_complete.last_agent_message` is null on a `/compact` turn, and
  /// `token_count.info` on a count that only brings limits.
  static let lifecycleFields: [String: [String]] = [
    "session_meta": ["cli_version"],
    "task_started": ["turn_id", "root_turn_id"],
    "task_complete": ["turn_id", "last_agent_message"],
    "turn_aborted": ["turn_id"],
    "token_count": ["info", "rate_limits"],
  ]
  /// What a lifecycle record lacks of `lifecycleFields`, each as `<record>'s <field>` would name it. Empty for any other.
  private static func missingFields(type: String, payload: JSONValue?) -> [MissingField] {
    let record = type == "event_msg" ? payload?["type"]?.stringValue : type
    guard let record, let wanted = lifecycleFields[record], let payload else { return [] }
    var missing = wanted.filter { payload[$0] == nil }
    if record == "token_count", let info = payload["info"] { missing += tokenCountInfoProblems(info) }
    return missing.map { MissingField(record: record, field: $0) }
  }

  /// What a token count's `info` lacks of what Corc reads, or holds in another shape (#86 F3): a rotation will rest on these numbers. Null is legal: a count that only
  /// brings limits has no `info`, and a window Codex doesn't know is null (`Option<i64>`). A finding stands for the generation, so only these count.
  private static func tokenCountInfoProblems(_ info: JSONValue) -> [String] {
    switch info {
    case .null: return []
    case .object:
      var problems: [String] = []
      if let window = info["model_context_window"] {
        if window != .null, int(window) == nil { problems.append("info.model_context_window") }
      } else {
        problems.append("info.model_context_window")
      }
      if let usage = info["last_token_usage"] {
        if int(usage["total_tokens"]) == nil { problems.append("info.last_token_usage.total_tokens") }
      } else {
        problems.append("info.last_token_usage")
      }
      return problems
    default: return ["info"]
    }
  }

  /// A `session_meta` line says its thread is V2 and spawned by a thread: the two facts Codex refuses direct input on (0.164 `can_accept_direct_input`; captured,
  /// `"multi_agent_version":"v2"`, `"source":{"subagent":{"thread_spawn":{…}}}`). Anything else says no.
  static func saysV2SubAgent(metaLine line: Data) -> Bool {
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: line), let payload = fields["payload"] else { return false }
    return payload["multi_agent_version"]?.stringValue == "v2" && payload["source"]?["subagent"]?["thread_spawn"] != nil
  }

  /// The thread a `thread_settings_applied` line belongs to, `payload.thread_id`: the thread that applied
  /// those settings. A fork's copy of older history keeps each copied line's original owner; only the
  /// fork's own line, written after the copy, carries the fork's id (codex-cli 0.161.0 `protocol.rs`
  /// `ThreadSettingsAppliedEvent`, `core/src/session/thread_settings.rs` `applied_event`). nil for any
  /// other line, or an older one written with no id.
  static func threadSettingsOwner(line: Data) -> String? {
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: line),
      fields["type"]?.stringValue == "event_msg", fields["payload"]?["type"]?.stringValue == "thread_settings_applied"
    else { return nil }
    return fields["payload"]?["thread_id"]?.stringValue
  }

  private static func event(_ payload: JSONValue?) -> CodexRolloutRecord {
    guard let payload, let kind = payload["type"]?.stringValue else {
      return .malformed("A rollout event has no type.")
    }
    switch kind {
    case "task_started":
      return .turnStarted(
        turnID: payload["turn_id"]?.stringValue, windowTokens: int(payload["model_context_window"]),
        rootTurnID: payload["root_turn_id"]?.stringValue)
    case "turn_aborted":
      return .turnAborted(turnID: payload["turn_id"]?.stringValue)
    case "task_complete":
      return .turnCompleted(
        CodexTurnCompletion(
          turnID: payload["turn_id"]?.stringValue, lastAgentMessage: payload["last_agent_message"]?.stringValue,
          error: turnError(payload["error"])))
    case "token_count":
      return .tokenCount(tokenCount(payload))
    case "context_compacted":
      return .compacted
    case "item_completed" where subAgentItems.contains(payload["item"]?["type"]?.stringValue ?? ""):
      return .subAgentThread
    case "sub_agent_activity":
      return .subAgentThread
    default:
      return .other(type: "event_msg/\(kind)")
    }
  }

  /// The completed items that say a sub-agent's thread exists (lane-cx9 captures, codex-cli 0.161.0):
  /// multi-agent V2's `SubAgentActivity` (started, completed) and V1's `CollabAgentToolCall`.
  static let subAgentItems: Set<String> = ["SubAgentActivity", "CollabAgentToolCall"]
  /// V2's tool that reaches a sub-agent and asks for no turn, in its own namespace: a server's tool may share the name (Corc's own has a `send_message`).
  static let queueOnlyTool = "send_message"
  static let collaborationNamespace = "collaboration"

  private static func responseItem(_ payload: JSONValue?) -> CodexRolloutRecord {
    // The model's call to spawn a sub-agent, in either version: V2's `collaboration.spawn_agent`, V1's
    // `multi_agent_v1.spawn_agent` (lane-cx9 captures). A call that fails still counts (fail closed).
    if payload?["type"]?.stringValue == "function_call", payload?["name"]?.stringValue == "spawn_agent" {
      return .subAgentThread
    }
    if payload?["type"]?.stringValue == "function_call", payload?["name"]?.stringValue == queueOnlyTool,
      payload?["namespace"]?.stringValue == collaborationNamespace
    {
      return .subAgentThread
    }
    guard let payload, payload["type"]?.stringValue == "message" else { return .other(type: "response_item") }
    let text: String
    if case .array(let blocks)? = payload["content"] {
      text = blocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    } else {
      text = ""
    }
    switch payload["role"]?.stringValue {
    case "user":
      let kinds = strings(payload["internal_chat_message_metadata_passthrough"]?["content_item_kinds"])
      if CodexContextItem.isOwnersGoal(kinds: kinds) { return .goalCommand }
      return .userMessage(text: text, isContextItem: CodexContextItem.isContext(text: text, kinds: kinds))
    case "assistant": return .agentMessage(text: text)
    case let role: return .other(type: "response_item/message/\(role ?? "")")
    }
  }

  /// `task_complete.error`: null on a clean end. `codex_error_info` is a string in the local
  /// rollouts (`"other"`); the binary suggests an object form with `resets_at` for a usage limit
  /// (C0 synthetic). Both read; an error with no kind word is `unknown`.
  private static func turnError(_ value: JSONValue?) -> CodexTurnError? {
    guard let value, value != .null else { return nil }
    let info = value["codex_error_info"]
    switch info {
    case .string(let word)?:
      return CodexTurnError(kind: word, message: value["message"]?.stringValue, resetsAt: nil)
    case .object(let object)?:
      let word = object.keys.sorted().first ?? "unknown"
      let reset = object[word]?["resets_at"]?.numberValue
      return CodexTurnError(kind: word, message: value["message"]?.stringValue, resetsAt: SignalTime.epochDate(reset))
    default:
      return CodexTurnError(kind: "unknown", message: value["message"]?.stringValue, resetsAt: nil)
    }
  }

  private static func tokenCount(_ payload: JSONValue) -> CodexTokenCount {
    let info = payload["info"]
    let limits = payload["rate_limits"]
    var rateLimits: CodexRateLimits?
    if let limits, case .object = limits {
      rateLimits = CodexRateLimits(
        primary: CodexRateWindow(limits["primary"]), secondary: CodexRateWindow(limits["secondary"]),
        reachedType: limits["rate_limit_reached_type"]?.stringValue, planType: limits["plan_type"]?.stringValue)
    }
    return CodexTokenCount(
      windowTokens: int(info?["model_context_window"]),
      lastTotalTokens: int(info?["last_token_usage"]?["total_tokens"]),
      rateLimits: rateLimits)
  }

  /// An array of strings; nil for anything else, or when one element is not a string.
  private static func strings(_ value: JSONValue?) -> [String]? {
    guard case .array(let items)? = value else { return nil }
    let texts = items.compactMap(\.stringValue)
    return texts.count == items.count ? texts : nil
  }

  static func int(_ value: JSONValue?) -> Int? {
    value?.numberValue.flatMap { $0 >= 0 ? Int(exactly: $0) : nil }
  }
}

/// A field Corc reads that a lifecycle record came without (CX6).
public struct MissingField: Sendable, Equatable {
  public let record: String
  public let field: String
}

public struct CodexRolloutLine: Sendable, Equatable {
  /// The record's own `timestamp`.
  public let at: Date?
  public let record: CodexRolloutRecord
  /// What this record, if it is a lifecycle one, lacks of what Corc reads (`CodexRolloutRecordParser.lifecycleFields`).
  public let missingFields: [MissingField]
  /// What a `subAgentThread` record says of a sub-agent's life (M3).
  public let subAgentLife: CodexSubAgentLife?
  /// What a `turn_context` record says the session runs with (Q119, CX8). The record stays `.other`: it says nothing of the turn's life.
  public let turnContext: CodexSessionSettings?
  /// Who a `task_started` record says started its turn (0.164's `turn_attribution`, CX8). Nil on any other record, and on one with no such field: 0.164's `/compact`, and every turn of 0.161.
  public let turnTrigger: CodexTurnTrigger?
  /// A tool call's start or end that this record says (lane-mark7 item 2); nil on any other. The record keeps what it is besides: a `spawn_agent` call is a `subAgentThread` too.
  public let toolCall: CodexToolCallEdge?

  public init(
    at: Date?, record: CodexRolloutRecord, missingFields: [MissingField] = [], subAgentLife: CodexSubAgentLife? = nil,
    turnContext: CodexSessionSettings? = nil, turnTrigger: CodexTurnTrigger? = nil, toolCall: CodexToolCallEdge? = nil
  ) {
    self.at = at
    self.record = record
    self.missingFields = missingFields
    self.subAgentLife = subAgentLife
    self.turnContext = turnContext
    self.turnTrigger = turnTrigger
    self.toolCall = toolCall
  }
}

/// A Codex rollout record of a tool call's start or end (lane-mark7 item 2). The rollout writes no command begin or end records (none in CX1's 0.164 capture): it writes the model's
/// call (`function_call`, `custom_tool_call`, `local_shell_call`) as the model hands it over, before the tool runs, and its output (`function_call_output`, `custom_tool_call_output`)
/// once the tool returned; each line with its own `timestamp`, and both with the call's `call_id`. The command the call runs is born between the two (CX1 T3: `exec` from
/// 06:55:06.509 to 06:55:15.960, "Wall time 8.6 seconds").
public enum CodexToolCallEdge: Sendable, Equatable {
  case started(callID: String?)
  case ended(callID: String?)

  static let callTypes: Set<String> = ["function_call", "custom_tool_call", "local_shell_call"]
  static let outputTypes: Set<String> = ["function_call_output", "custom_tool_call_output"]

  /// The edge a line of type `type` with `payload` says; nil for any other line.
  init?(type: String, payload: JSONValue?) {
    guard type == "response_item", let kind = payload?["type"]?.stringValue else { return nil }
    let id = payload?["call_id"]?.stringValue
    if Self.callTypes.contains(kind) {
      self = .started(callID: id)
    } else if Self.outputTypes.contains(kind) {
      self = .ended(callID: id)
    } else {
      return nil
    }
  }
}

public enum CodexRolloutRecord: Sendable, Equatable {
  /// The first line; `cli_version` labels the readings. `id`: the thread the file is. `forked_from_id`:
  /// the thread this one was forked from (`/fork`, `/cd`). Codex appends patched copies of it later, and a
  /// fork of an older thread copies that thread's own: only the file's first line is its own (codex-cli
  /// 0.161.0 source, lane-cx4). `cwd`: the session's folder, which the status line draws as its folder item (round D). The owner's path: kept in
  /// memory only (`CodexThreadWatch.folder`), never logged, written or shown.
  case sessionMeta(cliVersion: String?, threadID: String? = nil, forkedFromID: String? = nil, cwd: String? = nil)
  /// `rootTurnID`: the turn a chain of turns started from. It is the turn's own id, except in a goal
  /// continuation, which Codex starts on its own right after a turn ends (C0b2 R5).
  case turnStarted(turnID: String?, windowTokens: Int?, rootTurnID: String? = nil)
  /// `turn_aborted`: an interrupted turn. C0b2: Esc writes it 26 ms later, with its `turn_id`, `reason`
  /// `"interrupted"` and its times, and no `task_complete`.
  case turnAborted(turnID: String?)
  case turnCompleted(CodexTurnCompletion)
  case tokenCount(CodexTokenCount)
  /// A user message. `isContextItem` marks the items Codex adds itself (`CodexContextItem`).
  case userMessage(text: String, isContextItem: Bool)
  /// The owner's `/goal` went in (codex-cli 0.161.0, C0b3 G1): Codex's `user.goal` item, written outside
  /// any turn about 165 ms after the Enter, for each goal change the owner makes (set, pause, resume,
  /// clear). No prompt record comes for it: this is what took the owner's Enter. The model's own goal
  /// tools write none.
  case goalCommand
  case agentMessage(text: String)
  case compacted
  /// The session has a second thread: the model's `spawn_agent` call, or Codex's completed item for a
  /// sub-agent (`CodexRolloutRecordParser.subAgentItems`). From then on the screen check (CT-122) reads the
  /// main conversation only from its own label.
  case subAgentThread
  case other(type: String)
  case malformed(String)

  /// `thread_settings_applied`: Codex wrote it when it opened a thread — a resume, or a fork, after the
  /// history the fork copied, which holds the parent's own such lines (`threadSettingsOwner` tells them
  /// apart; codex-cli 0.161.0 source, lane-cx4, review-cx4 delta).
  public var isThreadSettingsApplied: Bool { self == .other(type: "event_msg/thread_settings_applied") }

  /// The record says a turn ran: its start, its end, what only comes inside one. Not a context item: Codex can write those
  /// at a resume, with no turn.
  var saysATurnRan: Bool {
    switch self {
    case .turnStarted, .turnCompleted, .turnAborted, .tokenCount, .agentMessage, .compacted, .userMessage(_, isContextItem: false): true
    default: false
    }
  }

  /// A record no live run has proven yet (C0b delta 10, C0b2 deltas 3 and 5): a compaction, a failed
  /// `task_complete`, a limit report. A label for tests and evidence only: a reading after a compaction
  /// carries `provisionalParser` (`ContextReadingFold`), and a limit or a failed turn holds every write
  /// whatever its shape.
  public var isProvisional: Bool {
    switch self {
    case .compacted: true
    case .turnCompleted(let completion): completion.error != nil
    case .tokenCount(let count): count.rateLimits?.reachedType != nil
    case .sessionMeta, .turnStarted, .turnAborted, .userMessage, .goalCommand, .agentMessage, .subAgentThread, .other,
      .malformed:
      false
    }
  }
}

/// Who a Codex 0.164 `task_started` says started its turn (`turn_attribution.turn_trigger`).
public enum CodexTurnTrigger: Sendable, Equatable {
  /// A person's prompt, or Corc's: `user`.
  case user
  /// A goal's own turn: `goal`.
  case goal
  /// Another word.
  case other(String)

  /// nil for any other record, and for a turn with no word: it can't be told.
  init?(taskStarted payload: JSONValue?) {
    guard let payload, payload["type"]?.stringValue == "task_started",
      let word = payload["turn_attribution"]?["turn_trigger"]?.stringValue
    else { return nil }
    switch word {
    case "user": self = .user
    case "goal": self = .goal
    default: self = .other(word)
    }
  }

  /// A compaction inside this turn was the CLI's own: a prompt or a goal started the turn. A `/compact`'s turn has no trigger on 0.164.
  var makesACompactionTheCLIs: Bool { self == .user || self == .goal }
}

public struct CodexTurnCompletion: Sendable, Equatable {
  public let turnID: String?
  public let lastAgentMessage: String?
  public let error: CodexTurnError?
}

public struct CodexTurnError: Sendable, Equatable {
  /// The `codex_error_info` word: `usage_limit_exceeded`, `rate_limit_exceeded`,
  /// `context_window_exceeded`, `other`, …
  public let kind: String
  public let message: String?
  /// Only when the record carries it.
  public let resetsAt: Date?

  public var isUsageLimit: Bool { kind == "usage_limit_exceeded" }
  /// The turn failed because the context window is full (0.164 on the stand-in: `task_complete.error`, CX8).
  public var isContextFull: Bool { kind == "context_window_exceeded" }
}

public struct CodexTokenCount: Sendable, Equatable {
  /// `info.model_context_window`: Codex's own window for this session.
  public let windowTokens: Int?
  /// `info.last_token_usage.total_tokens`: what Codex's own "% left" counts (C0).
  public let lastTotalTokens: Int?
  public let rateLimits: CodexRateLimits?
}

public struct CodexRateLimits: Sendable, Equatable {
  public let primary: CodexRateWindow?
  public let secondary: CodexRateWindow?
  /// `rate_limit_reached_type`: null until a limit is reached.
  public let reachedType: String?
  public let planType: String?

  /// The window that holds the account shut: the full one (used ≥ 100 %) that opens last, so a "continue" at its
  /// reset can't fail on the other. A full window with no reset says the reset isn't known. Nil with none full: a window
  /// that is not full says nothing about a limit.
  var blockingWindow: CodexRateWindow? {
    let full = [primary, secondary].compactMap { $0 }.filter { ($0.usedPercent ?? 0) >= 100 }
    if let unknown = full.first(where: { $0.resetsAt == nil }) { return unknown }
    return full.max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }
  }
}

public struct CodexRateWindow: Sendable, Equatable {
  public let usedPercent: Double?
  public let windowMinutes: Int?
  public let resetsAt: Date?

  init?(_ value: JSONValue?) {
    guard let value, case .object = value else { return nil }
    usedPercent = value["used_percent"]?.numberValue
    windowMinutes = CodexRolloutRecordParser.int(value["window_minutes"])
    resetsAt = SignalTime.epochDate(value["resets_at"]?.numberValue)
  }
}

/// The user messages Codex writes itself (`<environment_context>`, `<user_instructions>`,
/// `<recommended_plugins>`, the `# AGENTS.md` block, a goal continuation's
/// `<codex_internal_context source="goal">`): not the user's own words (C0b2 delta 2).
///
/// The record's own `content_item_kinds` decides first (0.157.1 and 0.161.0 write it on every
/// message): the user's prompt has only the user's parts (`user.…`), one of them text (`user.text`);
/// `environments.environment_context`, `goal.internal_context` and the rest are Codex's. A record with
/// no kinds falls back to its text: a leading snake_case tag followed by `>` or a space, so a prompt
/// that starts with `<b>` stays a prompt. The `<codex_internal_context …>` family is Codex's whatever
/// the kinds say: a goal continuation repeats its objective, nonces included. An owner's `/goal` writes
/// `source="user_goal"` with kind `user.goal` (C0b3 G1) — the owner's act, but Codex's template, so no
/// typed prompt: the parser reads it as `goalCommand`, which takes the owner's Enter.
enum CodexContextItem {
  static let userText = "user.text"
  static let internalContextTag = "codex_internal_context"
  /// The owner's goal change (`user.goal`, or `user.goal.omitted` for an objective over 700 bytes).
  static let userGoal = "user.goal"

  /// The owner's `/goal` (C0b3 G1): every kind is `user.goal` or one of its forms.
  static func isOwnersGoal(kinds: [String]?) -> Bool {
    guard let kinds, !kinds.isEmpty else { return false }
    return kinds.allSatisfy { $0 == userGoal || $0.hasPrefix(userGoal + ".") }
  }

  /// The sources of Codex's own input that opens a turn no one typed: a goal's (`goal.internal_context`,
  /// C0b2 R5, C0b3 G1/G2a) and a daemon recovery's (source, 0.161.0).
  static let turnOpeningSources = ["goal", "daemon_recovery"]

  /// Whether `text` is Codex's own input for a turn it began on its own: the `<codex_internal_context …>`
  /// tag with one of `turnOpeningSources`. The owner's `/goal` (`source="user_goal"`) is not one.
  static func opensTurnOnItsOwn(text: String) -> Bool {
    guard leadingTag(text) == Substring(internalContextTag) else { return false }
    let opening = text.drop(while: \.isWhitespace).prefix { $0 != ">" }
    return turnOpeningSources.contains { opening.contains("source=\"\($0)\"") }
  }

  static func isContext(text: String, kinds: [String]?) -> Bool {
    if leadingTag(text).map({ $0 == internalContextTag }) ?? false { return true }
    guard let kinds, !kinds.isEmpty else { return matches(text) }
    return !(kinds.contains(userText) && kinds.allSatisfy { $0.hasPrefix("user.") })
  }

  /// The text-only rule, for a record with no kinds.
  static func matches(_ text: String) -> Bool {
    if text.drop(while: \.isWhitespace).hasPrefix("# AGENTS.md") { return true }
    return leadingTag(text)?.contains("_") ?? false
  }

  /// The name of the tag the text opens with — `<name>` or `<name attributes…>` — if it opens with one.
  private static func leadingTag(_ text: String) -> Substring? {
    let trimmed = text.drop(while: \.isWhitespace)
    guard trimmed.first == "<" else { return nil }
    let tag = trimmed.dropFirst().prefix { $0.isLetter || $0 == "_" }
    guard !tag.isEmpty, let next = trimmed.dropFirst(tag.count + 1).first, next == ">" || next.isWhitespace else {
      return nil
    }
    return tag
  }
}

extension CodexRolloutLine {
  /// The lifecycle signal of this record. A record without a timestamp uses `receivedAt`.
  /// `subscription` is the account the pane runs on: a limit hit names it. `context_window_exceeded`
  /// is a full context: Codex's own "full", and the only thing on Codex that asks (Q115, CX8). A clean turn end
  /// keeps the WHOLE reply: unlike Claude's spool head, nothing fills a Codex reply in later, and the
  /// rotation's capture needs a handoff's end marker (C0b delta 5). `turnLimits`: this turn's newest `rate_limits`, the only
  /// place 0.164 writes a limit's window and reset (CX1, D3): `task_complete` has none, and `rate_limit_reached_type` is
  /// null. With none full, or none at all, the hit's window and reset stay unknown: no reset is ever guessed.
  public func signal(
    generation: UInt64, subscription: Subscription, receivedAt: Date, turnLimits: CodexRateLimits? = nil
  ) -> AgentSignal? {
    let at = self.at ?? receivedAt
    let kind: AgentSignal.Kind
    switch record {
    case .turnStarted(let turnID, _, let rootTurnID):
      kind = .turnStarted(turnID: turnID, isContinuation: Self.isContinuation(turnID: turnID, rootTurnID: rootTurnID))
    case .turnAborted(let turnID):
      kind = .turnAborted(turnID: turnID)
    case .turnCompleted(let completion):
      if let error = completion.error {
        let blocking = turnLimits?.blockingWindow
        let hit = UsageLimitHit(
          subscription: subscription, window: blocking.map { UsageLimitWindow(codexWindowMinutes: $0.windowMinutes) } ?? .unknown,
          resetsAt: error.resetsAt ?? blocking?.resetsAt, observedAt: at)
        kind = .turnFailed(TurnFailure(error: error.kind, kind: Self.failureKind(of: error, hit: hit),
          message: error.message, turnID: completion.turnID))
      } else {
        let reply = completion.lastAgentMessage
        kind = .turnEnded(
          TurnEnd(
            turnID: completion.turnID, replyHead: reply, replyLength: reply?.utf8.count,
            replyMarkers: reply.map { PromptMarkers.markers(in: $0) } ?? []))
      }
    case .tokenCount(let count):
      guard count.rateLimits?.reachedType != nil else { return nil }
      kind = .limitReported(Self.limit(limits: count.rateLimits, subscription: subscription, at: at))
    case .userMessage(let text, let isContextItem):
      guard !isContextItem else { return nil }
      kind = .promptRecorded(markers: PromptMarkers.markers(in: text))
    case .compacted:
      kind = .compactionFinished(postTokens: nil)
    case .malformed(let reason):
      kind = .unrecognized(reason)
    case .goalCommand:
      kind = .goalCommand
    case .sessionMeta, .agentMessage, .subAgentThread, .other:
      return nil
    }
    return AgentSignal(generation: generation, at: at, kind: kind)
  }

  private static func failureKind(of error: CodexTurnError, hit: UsageLimitHit) -> TurnFailure.Kind {
    if error.isUsageLimit { return .usageLimit(hit) }
    if error.isContextFull { return .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)) }
    return .other
  }

  /// A turn whose root is another turn: Codex started it on its own, with no input (C0b2 R5). A first
  /// goal turn has root = turn (C0b3 G1, G2a): its goal item tells instead (`AgentPaneSignals`).
  static func isContinuation(turnID: String?, rootTurnID: String?) -> Bool {
    guard let turnID, let rootTurnID else { return false }
    return rootTurnID != turnID
  }

  /// The window that is full (used ≥ 100 %) names the hit and its reset; with none full, the window
  /// and the reset are unknown (a window that is not full says nothing about this hit).
  private static func limit(limits: CodexRateLimits?, subscription: Subscription, at: Date) -> UsageLimitHit {
    let full = limits?.blockingWindow
    return UsageLimitHit(
      subscription: subscription, window: full.map { UsageLimitWindow(codexWindowMinutes: $0.windowMinutes) } ?? .unknown,
      resetsAt: full?.resetsAt, observedAt: at)
  }
}
