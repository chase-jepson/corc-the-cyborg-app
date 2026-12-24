import Foundation
import SessionAllocation

/// One line of a Claude transcript (`<config>/projects/<slug>/<session-id>.jsonl`), as Corc
/// reads it (S1 #2). Sidechain (subagent) records are skipped; record types Corc does not use
/// (`last-prompt`, `mode`, `cost-state`, `ai-title`, …) are `other`.
public enum ClaudeTranscriptRecord: Sendable, Equatable {
  /// A prompt the user (or Corc) submitted.
  case userPrompt(ClaudeUserPrompt)
  /// A teammate's idle notice or its message to the lead (V1n delta 5, V1o F6): a main-chain user record with the
  /// RUNNING prompt's `promptId` and no `turnOrigin`, `origin`, `promptSource` or `isMeta`, its text
  /// "Another Claude session sent a message:" and a `<teammate-message` tag. Claude starts a lead turn for it with
  /// no hook at all. A person's prompt with the same text names its origin, so it stays a `userPrompt`.
  case teammateMessage(ClaudeUserPrompt)
  /// The record of a slash command a person typed: `<command-message>`… with `turnOrigin` "human" (lane-cl3c,
  /// 2.1.296). Its `UserPromptSubmit` was the prompt; the record only says a person started that turn. No prompt.
  case personCommand(promptID: String?)
  /// A prompt folded into the running turn (V1i N(b)): one typed while Claude was busy, or a background
  /// task's notification that came during a turn. Claude 2.1.295 stores it as an `attachment` record of
  /// type `queued_command`, not a `user` record; its `UserPromptSubmit` fired on its own, and no `Stop`
  /// of its own follows: the turn's one `Stop` and final reply may answer it.
  case queuedCommand(ClaudeQueuedCommand)
  /// A tool result Claude stores as a `user` record. Not a prompt.
  case toolResult
  case assistant(ClaudeAssistantRecord)
  /// An assistant record with `isApiErrorMessage` (a usage limit, a full context, a failed login, …).
  case apiError(ClaudeAPIError)
  /// `system`/`turn_duration`: the turn's final records are on disk (C0: it lands after `Stop`). It comes
  /// only after the turn's FINAL `Stop` (V1l R1): one a Stop hook kept going gets none until it ends.
  case turnDuration(at: Date?)
  /// The `isMeta` "Stop hook feedback:" user record (V1l R1): a Stop hook — an active `/goal`, or any hook that
  /// blocks — refused the turn's `Stop`, and the same turn goes on with the turn's own prompt id. No prompt.
  case stopHookFeedback(promptID: String?, at: Date?)
  /// `system`/`compact_boundary`.
  case compactBoundary(ClaudeCompaction)
  /// The summary Claude stores after a compaction. Not a prompt.
  case compactSummary
  /// A subagent's record (`isSidechain:true`). Skipped: a subagent that overflows its own window
  /// fails one tool call, not the session (final #1).
  case sidechain
  case other(type: String)
  /// Not JSON, no `type`, or a record Corc needs whose fields are broken. A reading built on
  /// it is unavailable.
  case malformed(String)
}

public struct ClaudeUserPrompt: Sendable, Equatable {
  public let promptID: String?
  public let text: String
  public let at: Date?
  /// Who submitted it, as the record says (V1h V2): `promptSource` ("typed", "queued", "system", …) and
  /// `origin.kind` ("human", "task-notification", …). nil when the record has none.
  public let source: String?
  public let origin: String?
  /// Who started its turn, as the record says (V1j delta 1): `turnOrigin` "human" is a person; "scheduled"
  /// (a cron or `/loop` fire), "task_notification", "auto_continuation", "system", "peer", "sdk", … is a turn
  /// Claude started itself. A cron fire's record has it and no `origin`. nil when the record has none.
  public let turnOrigin: String?

  /// The `promptSource` values of a prompt a person submitted: typed, typed while a turn ran, or a
  /// suggestion accepted (Claude 2.1.295 counts these three as the user's).
  static let personSources: Set<String> = ["typed", "queued", "suggestion_accepted"]
  /// The `turnOrigin` and `origin.kind` of a turn a person started.
  static let personOrigin = "human"

  init(promptID: String?, text: String, at: Date?, source: String? = nil, origin: String? = nil, turnOrigin: String? = nil) {
    self.promptID = promptID
    self.text = text
    self.at = at
    self.source = source
    self.origin = origin
    self.turnOrigin = turnOrigin
  }

  /// Corc ids and nonces in the prompt (A11).
  public var markers: [String] { PromptMarkers.markers(in: text) }

  /// Claude submitted it itself: a background task finished (V1h V2).
  public var isTaskNotification: Bool { origin == ClaudeHookProjection.taskNotificationOrigin }

  /// A person submitted it: `origin.kind` "human", a person's `promptSource` and — when the record names who
  /// started the turn — `turnOrigin` "human" (V1j delta 1). A record that says less is not known to be anyone's.
  public var isPersonTyped: Bool {
    origin == Self.personOrigin && source.map(Self.personSources.contains) == true
      && (turnOrigin == nil || turnOrigin == Self.personOrigin)
  }

  /// Claude started its turn itself, the record says (V1j delta 1): `turnOrigin` is not "human", or — in a
  /// record with no `turnOrigin` — `origin.kind` is not. A record that names neither says nothing.
  public var isClaudeStarted: Bool {
    if let turnOrigin { return turnOrigin != Self.personOrigin }
    return origin.map { $0 != Self.personOrigin } ?? false
  }
}

public struct ClaudeQueuedCommand: Sendable, Equatable {
  public let text: String
  /// `origin.kind` ("human", "task-notification", …); with none, "task-notification" when its
  /// `commandMode` says so, as Claude reads it; else nil.
  public let origin: String?
  public let at: Date?

  /// Claude submitted it itself: a background task finished (V1h V2).
  public var isTaskNotification: Bool { origin == ClaudeHookProjection.taskNotificationOrigin }

  /// Claude queued it itself, the record says: an `origin.kind` that is not "human" — a background task's
  /// notification, or an auto-continuation such as the "Goal set: …" an immediate `/goal` typed while busy
  /// queues (V1l R1, delta 2). A prompt a person typed while busy says "human" (V1k); one that names no one is
  /// not known to be Claude's.
  public var isClaudeStarted: Bool { origin.map { $0 != ClaudeUserPrompt.personOrigin } ?? false }
}

public struct ClaudeAssistantRecord: Sendable, Equatable {
  public let messageID: String?
  /// The record's text blocks, joined. Thinking and tool-use blocks are not text.
  public let text: String
  public let usage: ClaudeUsage?
  public let stopReason: String?
  public let at: Date?
}

/// An assistant record's `usage`. Claude's own context count excludes output tokens (C0).
public struct ClaudeUsage: Sendable, Equatable {
  public let inputTokens: Int
  public let cacheCreationInputTokens: Int
  public let cacheReadInputTokens: Int
  public let outputTokens: Int

  /// Input + cache creation + cache read. Nil when the sum does not fit an Int (B10).
  public var contextTokens: Int? {
    CheckedNumber.sum([inputTokens, cacheCreationInputTokens, cacheReadInputTokens])
  }
}

public struct ClaudeAPIError: Sendable, Equatable {
  /// `error` (`rate_limit`, `invalid_request`, `authentication_failed`, …).
  public let error: String?
  /// `apiError` (`usage_limit_reached`, …).
  public let apiError: String?
  public let kind: Kind
  public let at: Date?

  public enum Kind: Sendable, Equatable {
    /// The window and reset time from `apiErrorParams.rate_limit_info`.
    case usageLimit(window: UsageLimitWindow, resetsAt: Date?)
    /// `invalid_request` and a text block starting "Prompt is too long" (R-C8); counts from
    /// `errorDetails` when present.
    case contextExhausted(ContextExhaustion)
    case other
  }
}

public struct ClaudeCompaction: Sendable, Equatable {
  public let trigger: String?
  public let preTokens: Int?
  public let postTokens: Int?
  public let at: Date?
}

public enum ClaudeTranscriptParser {
  public static func parse(line: Data) -> ClaudeTranscriptRecord {
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: line) else {
      return .malformed("A transcript line is not JSON.")
    }
    guard let type = fields["type"]?.stringValue else { return .malformed("A transcript record has no type.") }
    if case .bool(true)? = fields["isSidechain"] { return .sidechain }
    let at = SignalTime.isoDate(fields["timestamp"]?.stringValue)
    switch type {
    case "user": return user(fields, at: at)
    case "attachment": return attachment(fields, at: at)
    case "assistant": return assistant(fields, at: at)
    case "system": return system(fields, at: at)
    default: return .other(type: type)
    }
  }

  private static func user(_ fields: [String: JSONValue], at: Date?) -> ClaudeTranscriptRecord {
    if case .bool(true)? = fields["isCompactSummary"] { return .compactSummary }
    let turnOrigin = fields["turnOrigin"]?.stringValue
    // A cron fire's prompt is an `isMeta` record that says Claude started its turn (V1j delta 1). Other
    // `isMeta` records — a skill's text riding with a typed command (`turnCompanion`), a local command's
    // caveat — name no one: they are no prompt, and neither is one this reader can't take apart.
    var isMeta = false
    if case .bool(true)? = fields["isMeta"] {
      isMeta = true
      if case .bool(true)? = fields["turnCompanion"] { return .other(type: "user/meta") }
      if isStopHookFeedback(fields["message"]?["content"]) {
        return .stopHookFeedback(promptID: fields["promptId"]?.stringValue, at: at)
      }
      guard let turnOrigin, turnOrigin != ClaudeUserPrompt.personOrigin else { return .other(type: "user/meta") }
    }
    guard let content = fields["message"]?["content"] else {
      return isMeta ? .other(type: "user/meta") : .malformed("A user record has no content.")
    }
    let promptID = fields["promptId"]?.stringValue
    let text: String
    switch content {
    case .string(let value):
      text = value
    case .array(let blocks):
      if blocks.contains(where: { $0["type"]?.stringValue == "tool_result" }) { return .toolResult }
      text = blocks.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    default:
      return isMeta ? .other(type: "user/meta") : .malformed("A user record's content has an unknown shape.")
    }
    // Every key that says who sent a prompt is absent: a person's record names all three (V1o).
    let namesNoSender = ["turnOrigin", "origin", "promptSource"].allSatisfy { (fields[$0] ?? .null) == .null }
    if !isMeta, namesNoSender, isTeammateMessage(text) {
      return .teammateMessage(ClaudeUserPrompt(promptID: promptID, text: text, at: at))
    }
    if isClaudeOwnRecord(text) {
      // A slash command's own record names who started its turn (lane-cl3c, 2.1.296): a cron or `/loop` fire
      // of a `/` prompt is a prompt Claude started; a person's is the record of the command they typed. So does
      // the output record of a local command that started a turn (V1l delta 3).
      guard namesItsTurn(text, promptID: promptID), let turnOrigin else { return .other(type: "user/claude-own") }
      if turnOrigin == ClaudeUserPrompt.personOrigin { return .personCommand(promptID: promptID) }
    }
    return .userPrompt(
      ClaudeUserPrompt(
        promptID: promptID, text: text, at: at, source: fields["promptSource"]?.stringValue,
        origin: fields["origin"]?["kind"]?.stringValue, turnOrigin: turnOrigin))
  }

  /// An `attachment` record: a `queued_command` is a prompt folded into the running turn; any other
  /// attachment is no prompt. (Its `queue-operation` records, `enqueue` … `remove` with reason
  /// `absorbed_mid_turn`, say the same and are not read.)
  private static func attachment(_ fields: [String: JSONValue], at: Date?) -> ClaudeTranscriptRecord {
    guard let attachment = fields["attachment"], attachment["type"]?.stringValue == "queued_command" else {
      return .other(type: "attachment")
    }
    let mode = attachment["commandMode"]?.stringValue
    let origin =
      attachment["origin"]?["kind"]?.stringValue
      ?? (mode == ClaudeHookProjection.taskNotificationOrigin ? ClaudeHookProjection.taskNotificationOrigin : nil)
    return .queuedCommand(
      ClaudeQueuedCommand(
        text: attachment["prompt"]?.stringValue ?? "", origin: origin,
        at: at ?? SignalTime.isoDate(attachment["timestamp"]?.stringValue)))
  }

  /// The start of a teammate's idle notice and of its message to the lead, as Claude 2.1.296 and 2.1.302 write them
  /// (V1n, V1o `transcript-records.jsonl`).
  static let teammateMessageStart = "Another Claude session sent a message:\n<teammate-message "

  static func isTeammateMessage(_ text: String) -> Bool {
    text.hasPrefix(teammateMessageStart)
  }

  /// User records Claude writes itself, not prompts: an interrupt marker and the records of local
  /// slash and shell commands. They never start a turn or count as a prompt (review #1, #13) — save a slash
  /// command's own record that says who started its turn (`isCommandRecord` with a `turnOrigin`, lane-cl3c).
  static let claudeOwnRecordStarts = [
    "[Request interrupted by user", "<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>",
    "<command-name>", "<command-message>", "<command-args>", "<bash-input>", "<bash-stdout>", "<bash-stderr>",
  ]

  static func isClaudeOwnRecord(_ text: String) -> Bool {
    let trimmed = text.drop(while: \.isWhitespace)
    return claudeOwnRecordStarts.contains { trimmed.hasPrefix($0) }
  }

  /// The starts of a slash command's own record. A local command's (`/cost`, `/exit`) has no `turnOrigin`, and
  /// no `UserPromptSubmit` comes with it.
  static let commandRecordStarts = ["<command-message>", "<command-name>"]

  static func isCommandRecord(_ text: String) -> Bool {
    let trimmed = text.drop(while: \.isWhitespace)
    return commandRecordStarts.contains { trimmed.hasPrefix($0) }
  }

  /// The start of a local command's output record. A `/goal <c>` typed at idle starts a turn: its `<command-name>`
  /// record has no `turnOrigin`, and its "Goal set: <c>" output record, with the turn's prompt id, has it (V1l
  /// R1, delta 3).
  static let localCommandOutputStart = "<local-command-stdout>"

  /// A record of Claude's own that says who started its turn when it has a `turnOrigin`: a slash command's own
  /// record, or a local command's output record with a prompt id.
  static func namesItsTurn(_ text: String, promptID: String?) -> Bool {
    let trimmed = text.drop(while: \.isWhitespace)
    return isCommandRecord(text) || (promptID != nil && trimmed.hasPrefix(localCommandOutputStart))
  }

  /// The text a blocking Stop hook's `isMeta` record starts with (V1l R1): "Stop hook feedback:", then the
  /// hook's reason. Claude writes it for any Stop hook that blocks — a `/goal`'s judge, or a hook of the owner's.
  static let stopHookFeedbackStart = "Stop hook feedback:"

  private static func isStopHookFeedback(_ content: JSONValue?) -> Bool {
    let text: String? =
      switch content {
      case .string(let value)?: value
      case .array(let blocks)?: blocks.first { $0["type"]?.stringValue == "text" }?["text"]?.stringValue
      default: nil
      }
    return text?.hasPrefix(stopHookFeedbackStart) ?? false
  }

  private static func assistant(_ fields: [String: JSONValue], at: Date?) -> ClaudeTranscriptRecord {
    if case .bool(true)? = fields["isApiErrorMessage"] { return .apiError(apiError(fields, at: at)) }
    guard let message = fields["message"], case .object = message else {
      return .malformed("An assistant record has no message.")
    }
    var usage: ClaudeUsage?
    if let rawUsage = message["usage"] {
      guard let parsed = Self.usage(rawUsage) else { return .malformed("An assistant record's usage is incomplete.") }
      usage = parsed
    }
    var text: [String] = []
    if case .array(let blocks)? = message["content"] {
      text = blocks.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
    }
    return .assistant(
      ClaudeAssistantRecord(
        messageID: message["id"]?.stringValue, text: text.joined(separator: "\n"), usage: usage,
        stopReason: message["stop_reason"]?.stringValue, at: at))
  }

  private static func system(_ fields: [String: JSONValue], at: Date?) -> ClaudeTranscriptRecord {
    switch fields["subtype"]?.stringValue {
    case "turn_duration":
      return .turnDuration(at: at)
    case "compact_boundary":
      let metadata = fields["compactMetadata"]
      let count = { (key: String) in metadata?[key]?.numberValue.flatMap { Int(exactly: $0) } }
      return .compactBoundary(
        ClaudeCompaction(
          trigger: metadata?["trigger"]?.stringValue, preTokens: count("preTokens"), postTokens: count("postTokens"),
          at: at))
    case let subtype:
      return .other(type: "system/\(subtype ?? "")")
    }
  }

  private static func usage(_ value: JSONValue) -> ClaudeUsage? {
    let count = { (key: String) -> Int? in
      value[key]?.numberValue.flatMap { $0 >= 0 ? Int(exactly: $0) : nil }
    }
    guard let input = count("input_tokens"), let creation = count("cache_creation_input_tokens"),
      let read = count("cache_read_input_tokens"), let output = count("output_tokens")
    else { return nil }
    return ClaudeUsage(
      inputTokens: input, cacheCreationInputTokens: creation, cacheReadInputTokens: read, outputTokens: output)
  }

  /// The limit record's shape is from the 2.1.293 binary (C0 A-C1; no real hit yet): `error`
  /// `rate_limit`, `apiError` `usage_limit_reached`, `apiErrorParams.rate_limit_info{resetsAt
  /// (epoch s), rateLimitType}`. The reply text ("resets 7pm …") is never parsed for a time. The
  /// full-context record (R-C8) is `error` `invalid_request` with a text block starting "Prompt is
  /// too long"; the error alone is shared by other bad requests, so both are required.
  private static func apiError(_ fields: [String: JSONValue], at: Date?) -> ClaudeAPIError {
    let error = fields["error"]?.stringValue
    let apiError = fields["apiError"]?.stringValue
    var text: String?
    if case .array(let blocks)? = fields["message"]?["content"] {
      text = blocks.first { $0["type"]?.stringValue == "text" }?["text"]?.stringValue
    }
    let kind: ClaudeAPIError.Kind
    if error == "rate_limit" || apiError == "usage_limit_reached" {
      let info = fields["apiErrorParams"]?["rate_limit_info"]
      kind = .usageLimit(
        window: UsageLimitWindow(claudeRateLimitType: info?["rateLimitType"]?.stringValue),
        resetsAt: SignalTime.epochDate(info?["resetsAt"]?.numberValue))
    } else if ContextExhaustion.isClaudeOverflow(error: error, text: text) {
      let counts = ContextExhaustion.tokenCounts(fromErrorDetails: fields["errorDetails"]?.stringValue)
      kind = .contextExhausted(
        ContextExhaustion(source: .failedTurn, requestTokens: counts?.request, limitTokens: counts?.limit))
    } else {
      kind = .other
    }
    return ClaudeAPIError(error: error, apiError: apiError, kind: kind, at: at)
  }
}
