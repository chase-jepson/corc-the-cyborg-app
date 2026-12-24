import Foundation

/// A CLI's `major.minor.patch`, read from its `--version` line (`2.1.286 (Claude Code)`) or from
/// Claude's init event (`claude_code_version`). Anything else reads as no version — and a run with
/// no version never starts (plan §3.3 step 3).
public struct AuditCLIVersion: Equatable, Sendable, CustomStringConvertible {
  public let major: Int
  public let minor: Int
  public let patch: Int

  public init(major: Int, minor: Int, patch: Int) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  /// The first word must be exactly three dot-separated runs of digits.
  public init?(reported text: String) {
    guard let word = text.split(whereSeparator: \.isWhitespace).first else { return nil }
    let parts = word.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }
    let numbers = parts.compactMap { part -> Int? in
      guard (1...9).contains(part.count), part.allSatisfy(\.isASCIIDigit) else { return nil }
      return Int(part)
    }
    guard numbers.count == 3 else { return nil }
    self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
  }

  public var minorVersion: AuditCLIMinorVersion {
    AuditCLIMinorVersion(major: major, minor: minor)
  }

  public var description: String { "\(major).\(minor).\(patch)" }
}

/// A pinned `major.minor`: every patch inside it runs, gated by the init attestation on every run
/// (plan C6).
public struct AuditCLIMinorVersion: Equatable, Sendable, CustomStringConvertible {
  public let major: Int
  public let minor: Int

  public init(major: Int, minor: Int) {
    self.major = major
    self.minor = minor
  }

  public var description: String { "\(major).\(minor).x" }
}

extension Character {
  fileprivate var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
