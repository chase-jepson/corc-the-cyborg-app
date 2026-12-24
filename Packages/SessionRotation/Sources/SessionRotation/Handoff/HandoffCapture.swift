import Foundation

/// The STATUS line a handoff ends with. "Continue" is written only for `working` (S3 #7).
public enum HandoffStatus: String, Sendable, Equatable {
  case working
  /// The session was told to wait, or needs the owner's OK or answer (Chase's ruling, 2026-11-04). No "Continue": a fresh session read that as the owner's go-ahead (CX8b, 2 of 3). Its Done banner
  /// stands until the owner's key, and other agents' messages still go in (`OwnerWait`).
  case waiting
  case done
  case blocked
  /// No STATUS line, or a value the request did not offer.
  case unknown
}

/// A handoff taken from a final reply.
public struct CapturedHandoff: Sendable, Equatable {
  public let text: String
  public let status: HandoffStatus

  public init(text: String, status: HandoffStatus) {
    self.text = text
    self.status = status
  }
}

/// Reads the handoff out of the predecessor's final message (S3 #5). Pure.
///
/// The handoff is the text between the line `CORC-HANDOFF-BEGIN <nonce>` and the last line
/// `CORC-HANDOFF-END <nonce>` after it. The old `COMMANDOS-HANDOFF-BEGIN` and `-END` words read the same
/// (`CorcWords`): a session an older build started answers with them. Markdown dressing around a marker line (backticks, `*`,
/// `#`, `>`) and a stop or colon after it are ignored. A missing marker, an empty handoff or another rotation's nonce is "not
/// received". The status is the last `STATUS:` line inside the markers, or with none there, outside them.
public enum HandoffCapture {
  public static func extract(from finalMessage: String, nonce: String) -> CapturedHandoff? {
    let lines = finalMessage.components(separatedBy: .newlines)
    let begins = RotationTemplates.handoffBeginLines(nonce)
    let ends = RotationTemplates.handoffEndLines(nonce)
    guard let first = lines.firstIndex(where: { begins.contains(markerLine($0)) }),
          let last = lines.lastIndex(where: { ends.contains(markerLine($0)) }),
          first < last
    else { return nil }
    let inside = lines[(first + 1)..<last]
    let body = inside.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return nil }
    // The body's own line decides. With none, a line outside the markers is still the agent's word on this handoff: last one wins (CX8e).
    let outside = lines[..<first] + lines[(last + 1)...]
    let line = statusLine(in: inside) ?? statusLine(in: outside)
    return CapturedHandoff(text: body, status: line.map(statusWord) ?? .unknown)
  }

  /// The value of the last `STATUS:` line.
  public static func status(of handoff: String) -> HandoffStatus {
    statusLine(in: handoff.components(separatedBy: .newlines)).map(statusWord) ?? .unknown
  }

  /// The last `STATUS:` line of `lines`, undressed. A list bullet may stand before it.
  private static func statusLine(in lines: some Sequence<String>) -> String? {
    lines.map { bare(withoutBullet(bare($0))) }.last { $0.uppercased().hasPrefix("STATUS:") }
  }

  private static func statusWord(_ line: String) -> HandoffStatus {
    let value = line.dropFirst("STATUS:".count)
      .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`*_")))
      .lowercased()
      .prefix { $0.isLetter }
    return HandoffStatus(rawValue: String(value)).flatMap { $0 == .unknown ? nil : $0 } ?? .unknown
  }

  /// `line` without a leading `-`, `+` or `•` and its space. `bare` takes a `*` bullet already.
  private static func withoutBullet(_ line: String) -> String {
    guard let first = line.first, "-+•".contains(first), line.dropFirst().first?.isWhitespace == true else { return line }
    return String(line.dropFirst())
  }

  /// True when the successor's first reply carries `CORC-READY <nonce>` (or the old `COMMANDOS-READY <nonce>`) on a line of its own.
  public static func confirmsReadiness(_ reply: String, nonce: String) -> Bool {
    let ready = RotationTemplates.readyLines(nonce)
    return reply.components(separatedBy: .newlines).contains { ready.contains(markerLine($0)) }
  }

  /// A line as a marker is compared: `bare`, and without a stop or a colon after it, the punctuation a sentence leaves. The nonce is unique, so this can match no other line (CX8e).
  static func markerLine(_ line: String) -> String {
    var text = bare(line)
    while let last = text.last, last == "." || last == ":" { text = bare(String(text.dropLast())) }
    return text
  }

  /// A line without surrounding whitespace and Markdown dressing.
  static func bare(_ line: String) -> String {
    line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`*_#>")))
  }
}
