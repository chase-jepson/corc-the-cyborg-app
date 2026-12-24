#if DEBUG
import AgentSignalsCore
import Foundation
import SessionAllocation

/// Debug ▸ Simulate … (core-three §10; V1 F3.7, F4.1–F4.3): the spool lines a Claude session's hook and
/// status-line helpers would write at a usage limit or a full context, so those paths can be driven in
/// headed QA without spending a limit or filling a window. The App appends them to the agent's
/// `signals.jsonl`, as the helpers do; nothing is typed into the pane. The whole file is Debug only, so a
/// Release build has none of it.
public enum SignalSimulation: CaseIterable, Sendable {
  /// `StopFailure` `rate_limit`, with no window and no reset time. Any agent pane: a Codex pane gets the rollout's usage-limit turn end.
  case usageLimit
  /// The status line shows the 5-hour window full until a reset `resetDelay` away, then the
  /// `StopFailure`: Claude "should continue on its own" then, and 5 minutes past it the stale path. A Codex pane: its limit with that reset.
  case usageLimitResettingSoon
  /// The `StopFailure`, then Claude's `quota_auto_resume_stale` notice: the stale path and Show Pane.
  case usageLimitStale
  /// The `StopFailure`, then `quota_auto_resume_disabled`: Claude waits at its limit screen.
  case usageLimitAutoContinueOff
  /// `StopFailure` `invalid_request` with a reply that starts "Prompt is too long": a full context.
  case fullContext

  public static let resetDelay: TimeInterval = 60
  /// How long a simulated Codex turn runs before its limit.
  static let turnLength: TimeInterval = 0.1
  static let sessionID = "commandos-simulated"

  public var title: String {
    switch self {
    case .usageLimit: "Simulate Usage Limit"
    case .usageLimitResettingSoon: "Simulate Usage Limit, Reset in 1 Minute"
    case .usageLimitStale: "Simulate Usage Limit, Auto-Continue Stale"
    case .usageLimitAutoContinueOff: "Simulate Usage Limit, Auto-Continue Off"
    case .fullContext: "Simulate Full Context"
    }
  }

  /// The agent pane the lines are for.
  public struct Pane: Sendable {
    public let agent: String
    public let generation: UInt64
    public let provider: Provider
    /// Claude's transcript, as its hooks name it.
    public let transcriptPath: String?
    /// The version the session's own status line reported last.
    public let reportedVersion: String?
    /// The pane's context reading now. A status line carries the context too, so the reset repeats it.
    public let reading: ContextReading

    public init(
      agent: String, generation: UInt64, provider: Provider, transcriptPath: String?, reportedVersion: String?,
      reading: ContextReading
    ) {
      self.agent = agent
      self.generation = generation
      self.provider = provider
      self.transcriptPath = transcriptPath
      self.reportedVersion = reportedVersion
      self.reading = reading
    }
  }

  public enum Refusal: Error, Equatable {
    case claudeOnly
    case noStatusLineReading

    public var text: String {
      switch self {
      case .claudeOnly: "Only a Claude pane can take this simulation."
      case .noStatusLineReading: "This pane has no status-line reading yet: let a turn end first."
      }
    }
  }

  /// What the simulation feeds a pane: a Claude pane's spool lines (the hook and status-line helpers'), or a Codex
  /// pane's rollout lines (the records Codex writes to its own file, which Corc's Codex path reads).
  public enum Input: Sendable, Equatable {
    case spool([Data])
    case rollout([Data])
  }

  /// Whether a pane of `provider` can take this simulation. Only the limit simulations have a Codex meaning: the
  /// plain limit, and the reset a minute away. The stale and auto-continue notices are Claude's own, and Codex's
  /// full context has no captured record to copy.
  public func isAvailable(for provider: Provider) -> Bool {
    provider == .claude || self == .usageLimit || self == .usageLimitResettingSoon
  }

  /// The input for `pane` at `now`; or why the pane can't take it.
  public func input(for pane: Pane, at now: Date) -> Result<Input, Refusal> {
    guard isAvailable(for: pane.provider) else { return .failure(.claudeOnly) }
    guard pane.provider == .codex else { return lines(for: pane, at: now).map(Input.spool) }
    return .success(.rollout(Self.codexRollout(resettingAt: self == .usageLimit ? nil : now.addingTimeInterval(Self.resetDelay), now)))
  }

  /// A Codex turn that ends on a usage limit, as the rollout records one (CX5: `task_started`; the turn's
  /// `token_count` with its window full and its reset; `task_complete` with `usage_limit_exceeded`). With no
  /// reset the count is left out, so the limit reads "unknown", as a bare one does. The turn starts a moment before it
  /// fails, in milliseconds as Codex stamps them: at a limit already shown, the start is the session's resume, and a
  /// failure with the same stamp read as part of it, so a second simulation showed no limit (headed-1107d F2).
  private static func codexRollout(resettingAt reset: Date?, _ now: Date) -> [Data] {
    let turn = UUID().uuidString
    var records: [(String, [String: Any])] = [
      ("task_started", ["turn_id": turn, "root_turn_id": turn, "model_context_window": 258_400])
    ]
    if let reset {
      let window: [String: Any] = ["used_percent": 100.0, "window_minutes": 300, "resets_at": Int(reset.timeIntervalSince1970)]
      records.append(("token_count", ["info": NSNull(), "rate_limits": ["limit_id": "codex", "primary": window]]))
    }
    records.append((
      "task_complete",
      [
        "turn_id": turn, "last_agent_message": NSNull(),
        "error": ["message": "Corc simulated a usage limit (Debug).", "codex_error_info": "usage_limit_exceeded"],
      ]
    ))
    func stamp(_ date: Date) -> String {
      ISO8601DateFormatter.string(from: date, timeZone: TimeZone(identifier: "UTC")!, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
    }
    return records.compactMap { type, fields in
      var payload = fields
      payload["type"] = type
      let at = type == "task_started" ? now.addingTimeInterval(-turnLength) : now
      return try? JSONSerialization.data(withJSONObject: ["timestamp": stamp(at), "type": "event_msg", "payload": payload])
    }
  }

  /// The spool lines for a Claude `pane` at `now`, in order; or why the pane can't take them.
  public func lines(for pane: Pane, at now: Date) -> Result<[Data], Refusal> {
    guard pane.provider == .claude else { return .failure(.claudeOnly) }
    let limit = Self.hook("StopFailure", ["error": "rate_limit", "last_assistant_message": "Corc simulated a usage limit (Debug)."], pane, now)
    switch self {
    case .usageLimit:
      return .success([limit])
    case .usageLimitResettingSoon:
      guard let statusLine = Self.statusLine(resettingAt: now.addingTimeInterval(Self.resetDelay), pane, now) else {
        return .failure(.noStatusLineReading)
      }
      return .success([statusLine, limit])
    case .usageLimitStale:
      return .success([limit, Self.hook("Notification", ["notification_type": "quota_auto_resume_stale"], pane, now)])
    case .usageLimitAutoContinueOff:
      return .success([limit, Self.hook("Notification", ["notification_type": "quota_auto_resume_disabled"], pane, now)])
    case .fullContext:
      var fields = [
        "error": "invalid_request",
        "last_assistant_message": "\(ContextExhaustion.claudeTextPrefix) — Corc simulated a full context (Debug).",
      ]
      if let window = pane.reading.windowTokens {
        fields["error_details"] = "prompt is too long: \(window + window / 100) tokens > \(window) maximum"
      }
      return .success([Self.hook("StopFailure", fields, pane, now)])
    }
  }

  /// One hook line, as the hook helper writes it.
  private static func hook(_ event: String, _ fields: [String: String], _ pane: Pane, _ now: Date) -> Data {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = sessionID
    if let transcript = pane.transcriptPath { stdin["transcript_path"] = transcript }
    let data = (try? JSONSerialization.data(withJSONObject: stdin)) ?? Data()
    return ClaudeHookProjection.line(
      stdin: data, event: event, agent: pane.agent, generation: pane.generation, at: now)
  }

  /// A status-line update with the pane's own context reading and version, and the 5-hour window full
  /// until `reset`; nil without a status-line reading to repeat.
  private static func statusLine(resettingAt reset: Date, _ pane: Pane, _ now: Date) -> Data? {
    let reading = pane.reading
    guard reading.source == .claudeStatusLine, let window = reading.windowTokens, let percent = reading.usedPercent,
      let version = pane.reportedVersion
    else { return nil }
    var context: [String: Any] = ["context_window_size": window, "used_percentage": percent]
    if let tokens = reading.usedTokens {
      context["current_usage"] = [
        "input_tokens": tokens, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0,
      ]
    }
    let stdin: [String: Any] = [
      "session_id": sessionID, "version": version, "context_window": context,
      "rate_limits": ["five_hour": ["used_percentage": 100, "resets_at": Int(reset.timeIntervalSince1970)]],
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: stdin) else { return nil }
    return StatusLineProjection.line(stdin: data, agent: pane.agent, generation: pane.generation, at: now)
  }
}
#endif
