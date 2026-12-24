import Foundation

/// One Claude status-line update, read back from a spool line (A5, §3.3 input 2, S1 #5). Claude's
/// status-line stdin is the authoritative context source: its own window size and its own percent
/// (input + cache creation + cache read over the window; output excluded). It reads null before the
/// first turn and 0 right after a compaction until the next turn (C0).
public struct StatusLineSample: Sendable, Equatable {
  public let generation: UInt64
  public let at: Date
  public let sessionID: String?
  /// The Claude Code version that wrote the sample.
  public let version: String?
  public let modelID: String?
  /// `context_window.context_window_size`. Never guessed: nil when absent or not positive.
  public let windowTokens: Int?
  /// `context_window.used_percentage`, Claude's own number. Nil before the first turn.
  public let usedPercentage: Double?
  /// `current_usage` input + cache creation + cache read: the tokens Claude's percent counts. Nil
  /// when a part is absent or negative, or the sum does not fit an Int.
  public let contextTokens: Int?
  /// A `current_usage` part is below zero: the sample can't be trusted (B10 advisory b).
  public let hasNegativeUsage: Bool
  public let outputTokens: Int?
  public let fiveHour: RateWindowSample?
  public let sevenDay: RateWindowSample?
  /// C0-observed fields this sample lacked; the self-check reads it.
  public let missingFields: [String]
  /// The helper could not read Claude's stdin.
  public let isUnreadable: Bool

  init(generation: UInt64, at: Date, fields: [String: JSONValue]) {
    let number = { (key: String) in fields[key]?.numberValue }
    let usage = fields["usage"]
    self.generation = generation
    self.at = at
    self.sessionID = fields["session_id"]?.stringValue
    self.version = fields["version"]?.stringValue
    self.modelID = fields["model"]?.stringValue
    self.windowTokens = number("window").flatMap { $0 > 0 ? Int(exactly: $0.rounded()) : nil }
    self.usedPercentage = number("used_pct").flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    self.contextTokens = Self.contextTokens(usage)
    self.hasNegativeUsage = ["input", "cache_creation", "cache_read", "output"].contains {
      (usage?[$0]?.numberValue ?? 0) < 0
    }
    self.outputTokens = usage?["output"]?.numberValue.flatMap { Int(exactly: $0) }
    self.fiveHour = RateWindowSample(fields["limits"]?["five_hour"])
    self.sevenDay = RateWindowSample(fields["limits"]?["seven_day"])
    self.missingFields = fields["missing"].map { value in
      guard case .array(let items) = value else { return [] }
      return items.compactMap(\.stringValue)
    } ?? []
    if case .bool(true)? = fields["unreadable"] { self.isUnreadable = true } else { self.isUnreadable = false }
  }

  private static func contextTokens(_ usage: JSONValue?) -> Int? {
    guard let usage else { return nil }
    let parts = ["input", "cache_creation", "cache_read"].map { usage[$0]?.numberValue.flatMap { Int(exactly: $0) } }
    guard parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
    return CheckedNumber.sum(parts.compactMap { $0 })
  }
}

/// A 5-hour or weekly window from Claude's status line (`rate_limits`). Passive (PF12).
public struct RateWindowSample: Sendable, Equatable {
  public let usedPercentage: Double?
  public let resetsAt: Date?

  public init(usedPercentage: Double?, resetsAt: Date?) {
    self.usedPercentage = usedPercentage
    self.resetsAt = resetsAt
  }

  init?(_ value: JSONValue?) {
    guard let value, case .object = value else { return nil }
    self.usedPercentage = value["used_pct"]?.numberValue
    self.resetsAt = SignalTime.epochDate(value["resets_at"]?.numberValue)
  }
}

/// Builds the spool line for one status-line update (A5). The `commandos-agent statusline` helper
/// (S5) calls this with the stdin it got, appends the line, then runs the user's own status-line
/// command with the same bytes. Keeps the window, Claude's percent, the token split and the rate
/// limits — nothing else (no cwd, no cost, no session name).
public enum StatusLineProjection {
  /// The fields C0 saw (Claude Code 2.1.293). `used_percentage` may be null; it must be present.
  static let expectedFields = [
    "version", "context_window", "context_window.context_window_size", "context_window.used_percentage",
  ]

  public static func line(stdin: Data, agent: String, generation: UInt64, at: Date) -> Data {
    let envelope = Envelope(agent: agent, generation: generation, at: at)
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: stdin) else {
      return finish(StatusLine(envelope: envelope, isUnreadable: true))
    }
    let window = fields["context_window"]
    let usage = window?["current_usage"]
    var line = StatusLine(envelope: envelope, isUnreadable: false)
    line.sessionID = SignalSpool.head(fields["session_id"]?.stringValue, bytes: SignalSpool.maxFieldBytes)
    line.version = SignalSpool.head(fields["version"]?.stringValue, bytes: SignalSpool.maxFieldBytes)
    line.model = SignalSpool.head(fields["model"]?["id"]?.stringValue, bytes: SignalSpool.maxFieldBytes)
    line.window = window?["context_window_size"]?.numberValue
    line.usedPct = window?["used_percentage"]?.numberValue
    if let usage, case .object = usage {
      line.usage = Usage(
        input: usage["input_tokens"]?.numberValue, output: usage["output_tokens"]?.numberValue,
        cacheCreation: usage["cache_creation_input_tokens"]?.numberValue,
        cacheRead: usage["cache_read_input_tokens"]?.numberValue)
    }
    let limits = fields["rate_limits"]
    let fiveHour = Limit(limits?["five_hour"])
    let sevenDay = Limit(limits?["seven_day"])
    if fiveHour != nil || sevenDay != nil { line.limits = Limits(fiveHour: fiveHour, sevenDay: sevenDay) }
    let missing = expectedFields.filter { path in
      let keys = path.split(separator: ".").map(String.init)
      return keys.count == 1 ? fields[keys[0]] == nil : window?[keys[1]] == nil
    }
    line.missing = missing.isEmpty ? nil : missing
    return finish(line)
  }

  private static func finish(_ line: StatusLine) -> Data {
    (SignalSpool.encode(line) ?? Data()) + Data("\n".utf8)
  }

  private struct StatusLine: Encodable {
    let envelope: Envelope
    var sessionID: String?
    var version: String?
    var model: String?
    var window: Double?
    var usedPct: Double?
    var usage: Usage?
    var limits: Limits?
    var missing: [String]?
    var unreadable: Bool?

    init(envelope: Envelope, isUnreadable: Bool) {
      self.envelope = envelope
      self.unreadable = isUnreadable ? true : nil
    }

    enum CodingKeys: String, CodingKey {
      case v, src, agent, gen, at
      case sessionID = "session_id"
      case version, model, window
      case usedPct = "used_pct"
      case usage, limits, missing, unreadable
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(SignalSpool.formatVersion, forKey: .v)
      try container.encode(SignalSpool.statusLineSource, forKey: .src)
      try container.encode(envelope.agent, forKey: .agent)
      try container.encode(envelope.generation, forKey: .gen)
      try container.encode(envelope.at.timeIntervalSince1970, forKey: .at)
      try container.encodeIfPresent(sessionID, forKey: .sessionID)
      try container.encodeIfPresent(version, forKey: .version)
      try container.encodeIfPresent(model, forKey: .model)
      try container.encodeIfPresent(window, forKey: .window)
      try container.encodeIfPresent(usedPct, forKey: .usedPct)
      try container.encodeIfPresent(usage, forKey: .usage)
      try container.encodeIfPresent(limits, forKey: .limits)
      try container.encodeIfPresent(missing, forKey: .missing)
      try container.encodeIfPresent(unreadable, forKey: .unreadable)
    }
  }

  private struct Usage: Encodable {
    let input: Double?
    let output: Double?
    let cacheCreation: Double?
    let cacheRead: Double?

    enum CodingKeys: String, CodingKey {
      case input, output
      case cacheCreation = "cache_creation"
      case cacheRead = "cache_read"
    }
  }

  private struct Limits: Encodable {
    let fiveHour: Limit?
    let sevenDay: Limit?

    enum CodingKeys: String, CodingKey {
      case fiveHour = "five_hour"
      case sevenDay = "seven_day"
    }
  }

  private struct Limit: Encodable, Equatable {
    let usedPct: Double?
    let resetsAt: Double?

    init?(_ value: JSONValue?) {
      guard let value, case .object = value else { return nil }
      usedPct = value["used_percentage"]?.numberValue
      resetsAt = value["resets_at"]?.numberValue
    }

    enum CodingKeys: String, CodingKey {
      case usedPct = "used_pct"
      case resetsAt = "resets_at"
    }
  }
}
