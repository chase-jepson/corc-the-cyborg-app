import Foundation

/// Corc message ids and nonces inside prompt and reply text (A11, S1 #11). A marker is a run of
/// 8–64 hex digits with no ASCII letter or digit right before or after it, so `1a2b3c4d` matches in
/// `[Corc message 1a2b3c4d …]` (or the old `[CommandOS message 1a2b3c4d …]`), in `msg-1a2b3c4d` and inside Claude's `<pasted_content>` wrapper,
/// but not as the head of a longer hex run. Markers compare lowercased and whole: a message id never
/// matches the prefix of another token. Claude's 4-hex paste-tag ids are too short to count.
///
/// A body nonce counts only with its whole frame (`BodyFrame`, V1h delta 2): a marker that sits in a
/// frame line is left out unless the text holds both frame lines and the body's size between them, so
/// every reader of a record — the record watch, the message ledger, Retry's and restart's search — sees
/// a mangled body as "preface only".
///
/// The scan reads the text's UTF-8 bytes. Its work grows with the text's length only, and with `limit`
/// it stops once it has that many markers (review-cl1b LOW-5): the hook helper runs it on a whole prompt
/// or reply with a 200 ms deadline. The frame lines are found first, by searching for their words, so a
/// frame anywhere in the text still breaks its nonce.
public enum PromptMarkers {
  public static let minimumLength = 8
  public static let maximumLength = 64

  /// Every distinct marker in `text`, lowercased, in the order of first appearance, at most `limit`.
  public static func markers(in text: String, limit: Int = .max) -> [String] {
    var text = text
    return text.withUTF8 { markers(in: $0, limit: limit) }
  }

  private static func markers(in bytes: BodyFrame.Bytes, limit: Int) -> [String] {
    let framed = BodyFrame.framedRuns(in: bytes)
    let whole = framed.isEmpty ? [] : BodyFrame.wholeMarkers(of: framed, in: bytes)
    let broken = Set(framed.map(\.marker)).subtracting(whole)
    var found: [String] = []
    var seen = Set<String>()
    var index = 0
    while index < bytes.count, found.count < limit {
      guard isWordByte(bytes[index]) else {
        index += 1
        continue
      }
      let start = index
      var isHex = true
      while index < bytes.count, isWordByte(bytes[index]) {
        if !isHexByte(bytes[index]) { isHex = false }
        index += 1
      }
      guard isHex, index - start >= minimumLength, index - start <= maximumLength else { continue }
      let marker = lowercased(bytes, start..<index)
      if !broken.contains(marker), seen.insert(marker).inserted { found.append(marker) }
    }
    return found
  }

  /// The marker run that starts at `index`, with no letter or digit right before it; nil when the whole
  /// run there is not 8–64 hex digits.
  static func run(startingAt index: Int, in bytes: BodyFrame.Bytes) -> BodyFrame.Run? {
    guard index < bytes.count, index == 0 || !isWordByte(bytes[index - 1]) else { return nil }
    var end = index
    while end < bytes.count, end - index <= maximumLength, isWordByte(bytes[end]) { end += 1 }
    return run(index..<end, in: bytes)
  }

  /// The marker run that ends at `index`, with no letter or digit right after it; nil when the whole run
  /// there is not 8–64 hex digits.
  static func run(endingAt index: Int, in bytes: BodyFrame.Bytes) -> BodyFrame.Run? {
    guard index > 0, index == bytes.count || !isWordByte(bytes[index]) else { return nil }
    var start = index
    while start > 0, index - start <= maximumLength, isWordByte(bytes[start - 1]) { start -= 1 }
    guard start == 0 || !isWordByte(bytes[start - 1]) else { return nil }
    return run(start..<index, in: bytes)
  }

  /// `range` as a marker run: whole (nothing that joins it on either side) and 8–64 hex digits.
  private static func run(_ range: Range<Int>, in bytes: BodyFrame.Bytes) -> BodyFrame.Run? {
    guard (minimumLength...maximumLength).contains(range.count),
      range.upperBound == bytes.count || !isWordByte(bytes[range.upperBound]),
      range.allSatisfy({ isHexByte(bytes[$0]) })
    else { return nil }
    return BodyFrame.Run(start: range.lowerBound, end: range.upperBound, marker: lowercased(bytes, range))
  }

  /// The hex digits in `range`, lowercased.
  private static func lowercased(_ bytes: BodyFrame.Bytes, _ range: Range<Int>) -> String {
    String(unsafeUninitializedCapacity: range.count) { buffer in
      for (offset, index) in range.enumerated() { buffer[offset] = bytes[index] | 0x20 }
      return range.count
    }
  }

  /// An ASCII letter or digit: what a marker run is made of, and what may not touch it.
  static func isWordByte(_ byte: UInt8) -> Bool {
    isDigitByte(byte) || (byte | 0x20) &- 0x61 < 26
  }

  static func isDigitByte(_ byte: UInt8) -> Bool { byte &- 0x30 < 10 }

  private static func isHexByte(_ byte: UInt8) -> Bool {
    isDigitByte(byte) || (byte | 0x20) &- 0x61 < 6
  }

  /// True when `marker` (a valid marker) appears whole in `text`.
  public static func contains(_ marker: String, in text: String) -> Bool {
    guard isValid(marker) else { return false }
    return markers(in: text).contains(marker.lowercased())
  }

  /// 8–64 hex digits, nothing else.
  public static func isValid(_ marker: String) -> Bool {
    (minimumLength...maximumLength).contains(marker.count) && marker.unicodeScalars.allSatisfy(\.isHexDigit)
  }
}

extension Unicode.Scalar {
  fileprivate var isHexDigit: Bool {
    ("0"..."9").contains(self) || ("a"..."f").contains(self) || ("A"..."F").contains(self)
  }
}

/// Did the recipient record the prompt Corc typed (§3.4 circuit breaker, A11)? Delivered means
/// the recipient's own prompt record — Claude `UserPromptSubmit`, a Codex rollout user message —
/// holds the markers; a record holds a body's nonce only with its whole frame (`PromptMarkers`). Not
/// "any turn start": a background task can start a turn on its own. I1b should
/// run this over a per-write record watch: `recentSignals` keeps only the newest 64, so a busy pane
/// can push the record out and the check reads "unconfirmed" (fail closed, but a false alarm).
public enum PromptRecordCheck {
  /// How long a write may wait for its record before it is `unconfirmed` and the breaker opens.
  public static let confirmationWindow: TimeInterval = 5

  public enum Outcome: Sendable, Equatable {
    case recorded(at: Date)
    /// Not on record yet; the window is still open.
    case waiting
    /// Not on record and the window closed: mark the write uncertain and open the breaker. A later
    /// search may still find it (Retry and restart search before any re-type).
    case unconfirmed
  }

  /// `markers` are a write's `PromptInjection.recordMarkers`: ONE prompt record must hold them all —
  /// the preface's id and the body's nonce (review #4d).
  public static func check(
    markers: [String], writtenAt: Date, signals: [AgentSignal], now: Date,
    window: TimeInterval = confirmationWindow
  ) -> Outcome {
    guard !markers.isEmpty, markers.allSatisfy(PromptMarkers.isValid) else { return .unconfirmed }
    let wanted = Set(markers.map { $0.lowercased() })
    for signal in signals where signal.at >= writtenAt {
      switch signal.kind {
      case .promptSubmitted(_, let found), .promptRecorded(let found):
        if wanted.isSubset(of: Set(found)) { return .recorded(at: signal.at) }
      default:
        continue
      }
    }
    return now.timeIntervalSince(writtenAt) < window ? .waiting : .unconfirmed
  }
}
