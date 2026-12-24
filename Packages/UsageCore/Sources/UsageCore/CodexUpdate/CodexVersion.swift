import Foundation

/// A Codex release number, `major.minor.patch`: what `codex --version`, Codex's own update cache and
/// each package index print (0.157.1, 0.160.0). Anything else — a pre-release suffix, a missing or
/// extra part, a sign, a space — is not a release number, so it never makes an update note.
public struct CodexVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
  public let major: Int
  public let minor: Int
  public let patch: Int

  /// The longest part read: nine digits always fit an `Int`.
  static let partDigitLimit = 9

  public init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  /// Reads "0.160.0": three parts of 1 to 9 ASCII digits each.
  public init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    let numbers = parts.compactMap { part -> Int? in
      guard (1...Self.partDigitLimit).contains(part.utf8.count),
        part.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
      else { return nil }
      return Int(part)
    }
    guard parts.count == 3, numbers.count == 3 else { return nil }
    self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
  }

  /// By number, part by part: 0.9.0 comes before 0.10.0.
  public static func < (lhs: CodexVersion, rhs: CodexVersion) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }

  public var description: String { "\(major).\(minor).\(patch)" }
}

extension CodexVersion: Codable {
  /// Stored as its text, "0.160.0".
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let version = CodexVersion(text) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a Codex version: \(text)")
    }
    self = version
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}
