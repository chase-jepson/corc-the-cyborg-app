import Foundation

/// The id a message carries on the wire (plan §3.9, A11): the first 16 hex of its UUID, longer when a
/// message the recipient still has open already uses that prefix, never past 24 — the longest id
/// AgentSignalsCore's preface (`PromptLine.messagePreface`, the one preface template) fits in 300
/// characters with a 60-character sender. It sits in the preface, so the recipient's own record of the
/// prompt — Claude's `UserPromptSubmit`, a Codex rollout user message — holds it; with the attempt's body
/// nonce, that record is what makes the message delivered. Agents name a message by it in `ack_message`
/// and `message_status`.
///
/// Kept lowercase; shown uppercase in the preface (`7F3A91C25B0E44D1`). Reading accepts either case.
public struct MessageWireID: Hashable, Sendable, Codable, CustomStringConvertible {
  public static let minimumLength = 16
  public static let maximumLength = 24

  public let rawValue: String

  /// nil unless `string` is 16–24 hex digits.
  public init?(_ string: String) {
    let isHex = string.unicodeScalars.allSatisfy { scalar in
      ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }
    guard (Self.minimumLength...Self.maximumLength).contains(string.count), isHex else { return nil }
    rawValue = string.lowercased()
  }

  private init(checked rawValue: String) {
    self.rawValue = rawValue
  }

  /// The first run of ASCII letters and digits in `text` that is a wire id: `ack_message 7F3A91C25B0E44D1.`
  /// copied with its period, or with spaces or quotes around it, still names the message.
  public static func first(in text: String) -> MessageWireID? {
    var run = ""
    for scalar in text.unicodeScalars {
      if scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
        run.unicodeScalars.append(scalar)
        continue
      }
      if let id = MessageWireID(run) { return id }
      run = ""
    }
    return MessageWireID(run)
  }

  /// The shortest prefix of `message`'s hex, 16 to 24 digits, that no id in `taken` uses. With every
  /// length taken (a 96-bit clash) it returns the 24-digit prefix, and the ledger refuses the send rather
  /// than reuse an open id.
  public static func make(for message: UUID, avoiding taken: Set<MessageWireID>) -> MessageWireID {
    let hex = message.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    for length in minimumLength..<maximumLength {
      let candidate = MessageWireID(checked: String(hex.prefix(length)))
      if !taken.contains(candidate) { return candidate }
    }
    return MessageWireID(checked: String(hex.prefix(maximumLength)))
  }

  /// How the preface and the Messages list show it.
  public var display: String { rawValue.uppercased() }

  public var description: String { display }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let id = MessageWireID(try container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a message wire id")
    }
    self = id
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}
