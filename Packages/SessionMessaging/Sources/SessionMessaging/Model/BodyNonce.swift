import Foundation

/// The nonce one typing attempt puts in the message body's frame (its first line), next to the preface's
/// wire id. Fresh for every attempt, so no sender can write it into a body ahead of time, and a re-type
/// carries a new one. The ledger's `typing` record holds it, written before the first paste. A delivery
/// counts only when the recipient's own record holds both the wire id and this nonce: a record with the
/// preface alone means the body never arrived.
///
/// 16 lowercase hex digits: a whole hex run, as AgentSignalsCore's `PromptMarkers` finds one.
public struct BodyNonce: Hashable, Sendable, Codable, CustomStringConvertible {
  public static let length = 16

  public let rawValue: String

  /// nil unless `string` is 16 hex digits.
  public init?(_ string: String) {
    let isHex = string.unicodeScalars.allSatisfy { scalar in
      ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }
    guard string.count == Self.length, isHex else { return nil }
    rawValue = string.lowercased()
  }

  /// A new random nonce.
  public static func fresh() -> BodyNonce {
    let hex = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    return BodyNonce(String(hex.suffix(length)))!
  }

  public var description: String { rawValue }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let nonce = BodyNonce(try container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a body nonce")
    }
    self = nonce
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}
