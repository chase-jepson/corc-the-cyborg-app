import CryptoKit
import Foundation

/// The folder name of a project's message ledger, `messages/<project-key>/` (plan §3.7): the first 16
/// hex of SHA-256 of the canonical path of the agent's PROJECT root — the descriptor's project, never
/// the folder the agent was launched in (A25). An Own-copy agent runs in its own copy of the project
/// but shares the project's ledger, so it can message the agents in the project folder.
public struct ProjectKey: Hashable, Sendable, Codable, CustomStringConvertible {
  public static let hexCharacters = 16

  public let rawValue: String

  /// The key of the project whose root folder is `projectRoot`. A link, a trailing slash, a `..` or the
  /// `/System/Volumes/Data` firmlink spelling gives the same key as the plain path (`CanonicalPath`).
  public init(projectRoot: URL) {
    let path = CanonicalPath.withoutDataVolumePrefix(CanonicalPath.of(projectRoot))
    let digest = SHA256.hash(data: Data(path.utf8))
    rawValue = String(digest.map { String(format: "%02x", $0) }.joined().prefix(Self.hexCharacters))
  }

  /// A key read back from a folder name; nil unless it is 16 lowercase hex characters.
  public init?(rawValue: String) {
    let isHex = rawValue.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    guard rawValue.count == Self.hexCharacters, isHex else { return nil }
    self.rawValue = rawValue
  }

  public var description: String { rawValue }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let key = ProjectKey(rawValue: try container.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a project key")
    }
    self = key
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}
