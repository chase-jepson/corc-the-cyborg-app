import Foundation

/// `major.minor.patch` parsed from `git --version` ("git version 2.39.3 (Apple Git-146)").
public struct GitVersion: Comparable, Sendable {
  public let major: Int
  public let minor: Int
  public let patch: Int

  public init(major: Int, minor: Int, patch: Int = 0) {
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  public var display: String { "\(major).\(minor)" }

  /// The first whitespace-separated token that starts with a digit, split on `.`; nil when the
  /// output carries no recognizable version.
  public init?(versionOutput: String) {
    guard let token = versionOutput.split(whereSeparator: \.isWhitespace).first(where: { $0.first?.isNumber == true })
    else { return nil }
    let numbers = token.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) }
    guard numbers.count >= 2, let major = numbers[0], let minor = numbers[1] else { return nil }
    self.init(major: major, minor: minor, patch: numbers.count > 2 ? numbers[2] ?? 0 : 0)
  }

  public static func < (lhs: GitVersion, rhs: GitVersion) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }
}
