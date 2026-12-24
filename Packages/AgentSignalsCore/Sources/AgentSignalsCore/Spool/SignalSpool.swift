import Foundation
import SessionAllocation

/// The `agents/<id>/signals.jsonl` spool (§3.3, §3.7): one line per Claude hook run or status-line
/// update, written by the `commandos-agent` helper (S5) and tailed by the app (I1b). This package
/// owns both sides of the format — the helper builds each line with `ClaudeHookProjection` /
/// `StatusLineProjection`, and the app reads it with `SignalSpoolReader` — so writer and reader
/// cannot drift.
///
/// Line format v1 (JSON, sorted keys, one line, at most `maxLineBytes` + the newline):
/// `{"agent":"<AgentID>","at":<epoch seconds>,"gen":<generation>,"src":"hook"|"statusline","v":1, …}`
/// plus the projected fields. A hook line also has `"born":<epoch seconds>` when the helper could read its own start time: when Claude
/// started that hook run (lane-mark8 item 1). `at` is when the line was written; a reader of a line with no `born` places it by `at`. A projection keeps ids, kinds and markers only — never `tool_input`,
/// never a prompt body, at most 1 KB of a reply. A `Stop`'s whole reply that the rotation may need is kept
/// in a file of its own, named on the line (`ReplyCapture`).
public enum SignalSpool {
  public static let formatVersion = 1
  /// Under 4 KB, so one O_APPEND write of a line (plus newline) stays atomic.
  public static let maxLineBytes = 4000
  /// At most this much of a reply is kept (`reply_head`).
  public static let replyHeadBytes = 1024
  /// At most this many markers per text.
  public static let maxMarkers = 32

  static let hookSource = "hook"
  static let statusLineSource = "statusline"
  /// Ids, kinds and words copied from a CLI are cut to this length.
  static let maxFieldBytes = 256
  static let maxPathBytes = 1024

  static func encode<T: Encodable>(_ value: T) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try? encoder.encode(value)
  }

  /// `text` cut to at most `bytes` UTF-8 bytes on a character boundary.
  static func head(_ text: String?, bytes: Int) -> String? {
    guard let text else { return nil }
    guard text.utf8.count > bytes else { return text }
    var result = ""
    var used = 0
    for character in text {
      let size = character.utf8.count
      guard used + size <= bytes else { break }
      result.append(character)
      used += size
    }
    return result
  }
}

/// What one spool line holds, from the reader's side.
public enum SpoolEntry: Sendable, Equatable {
  case hook(ClaudeHookEvent)
  case statusLine(StatusLineSample)
  /// A line of another generation of this agent (the spool spans generations). Ignored.
  case otherGeneration(UInt64)
  /// A line naming another agent. Ignored.
  case otherAgent(String)
  /// Not a v1 spool line Corc can read. It may have been a permission prompt, so the reader
  /// treats it as an unrecognized lifecycle signal: hold until a clean turn end (fail closed).
  case unreadable(String)

  /// The lifecycle signal this line carries for `generation`, if any. Status-line samples carry no
  /// lifecycle; they feed `ContextReadingFold`.
  public func signal(generation: UInt64, receivedAt: Date) -> AgentSignal? {
    switch self {
    case .hook(let event): event.signal
    case .unreadable(let reason): AgentSignal(generation: generation, at: receivedAt, kind: .unrecognized(reason))
    case .statusLine, .otherGeneration, .otherAgent: nil
    }
  }
}

/// Reads spool lines for one agent generation (S1 #3). Lines of other generations are ignored.
public struct SignalSpoolReader: Sendable, Equatable {
  public let agent: String?
  public let generation: UInt64
  /// The account this generation runs on; a usage-limit failure names it.
  public let subscription: Subscription

  /// `agent` nil skips the agent check (the spool file is already per agent).
  public init(agent: String?, generation: UInt64, subscription: Subscription) {
    self.agent = agent
    self.generation = generation
    self.subscription = subscription
  }

  /// How far ahead of the reader's clock a line's time may be: a little skew between processes, never
  /// a line from the far future, which would outrank every later fact (B10 advisory a).
  public static let maxFutureSkew: TimeInterval = 24 * 60 * 60

  /// `now`: the reader's clock; a line stamped more than `maxFutureSkew` after it is unreadable.
  public func read(line: Data, now: Date = Date()) -> SpoolEntry {
    // Another generation's line is skipped without decoding it (review-i1b B4): a new generation's
    // first read of a full spool is up to 8 MB of them.
    if let lineGeneration = Self.quickGeneration(line), lineGeneration != generation {
      return .otherGeneration(lineGeneration)
    }
    guard let fields = try? JSONDecoder().decode([String: JSONValue].self, from: line) else {
      return .unreadable("A signal line is not JSON.")
    }
    guard fields["v"]?.numberValue == Double(SignalSpool.formatVersion) else {
      return .unreadable("A signal line has an unknown format version.")
    }
    guard let rawGeneration = fields["gen"]?.numberValue, let lineGeneration = UInt64(exactly: rawGeneration),
      let seconds = fields["at"]?.numberValue, seconds.isFinite
    else {
      return .unreadable("A signal line has no generation or time.")
    }
    guard seconds <= now.timeIntervalSince1970 + Self.maxFutureSkew else {
      return .unreadable("A signal line's time is in the future.")
    }
    if let agent, let lineAgent = fields["agent"]?.stringValue, lineAgent != agent { return .otherAgent(lineAgent) }
    guard lineGeneration == generation else { return .otherGeneration(lineGeneration) }
    let at = Date(timeIntervalSince1970: seconds)
    switch fields["src"]?.stringValue {
    case SignalSpool.hookSource:
      return .hook(ClaudeHookEvent(generation: generation, at: at, fields: fields, subscription: subscription))
    case SignalSpool.statusLineSource: return .statusLine(StatusLineSample(generation: generation, at: at, fields: fields))
    default: return .unreadable("A signal line has an unknown source.")
    }
  }
}

extension SignalSpoolReader {
  private static let generationKey = Array(#""gen":"#.utf8)

  /// A v1 line's `gen`, read without decoding it: the encoder escapes every quote inside a string and
  /// the line is flat, so the first raw `"gen":` is the envelope's key. nil when it is not there or not
  /// followed by digits and `,` or `}` — the full read then decides (a broken line of this generation
  /// still reads as unreadable).
  static func quickGeneration(_ line: Data) -> UInt64? {
    let bytes = [UInt8](line)
    let key = generationKey
    guard bytes.count > key.count else { return nil }
    for start in 0...(bytes.count - key.count) where bytes[start] == key[0] && Array(bytes[start..<(start + key.count)]) == key {
      var value: UInt64 = 0
      var index = start + key.count
      var digits = 0
      while index < bytes.count, (0x30...0x39).contains(bytes[index]), digits < 19 {
        value = value * 10 + UInt64(bytes[index] - 0x30)
        index += 1
        digits += 1
      }
      guard digits > 0, index < bytes.count, bytes[index] == UInt8(ascii: ",") || bytes[index] == UInt8(ascii: "}")
      else { return nil }
      return value
    }
    return nil
  }

  /// The signal one tail event carries for this generation: a line is read; a skipped oversized line,
  /// a reset (truncated, replaced, a roll of another file) or a lost file may have hidden a
  /// permission prompt or a failed turn, so it holds until the next clean turn end (review #5).
  public func signal(for event: JSONLTailEvent, receivedAt: Date) -> AgentSignal? {
    if case .line(let line) = event { return read(line: line).signal(generation: generation, receivedAt: receivedAt) }
    return event.missedSignal(generation: generation, at: receivedAt, source: "signal file")
  }
}

extension JSONLTailEvent {
  /// For any tailed file whose lines carry lifecycle signals (the spool, a Codex rollout): an
  /// `unrecognized` signal when the event may hide one, nil for a line.
  public func missedSignal(generation: UInt64, at: Date, source: String) -> AgentSignal? {
    let what: String
    switch self {
    case .line: return nil
    case .gap(let skipped): what = "skipped a \(skipped)-byte line in the \(source)"
    case .reset(.truncated): what = "found the \(source) cut short"
    case .reset(.replaced): what = "found the \(source) replaced"
    case .reset(.rewritten): what = "found the \(source) rewritten"
    case .fileMissing: what = "lost the \(source)"
    }
    return AgentSignal(
      generation: generation, at: at, kind: .unrecognized("Corc may have missed a signal: it \(what)."))
  }
}
