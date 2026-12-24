import Foundation

public enum FixtureGuardViolation: Error, Equatable, Sendable {
  case absoluteHomePath
  case token
  case privateKey
  case accountIdentifier
  case nonFixtureRepositoryName
  case invalidUTF8
  case invalidJSON
}

public struct FixtureGuard: Sendable {
  private let allowedRepositoryNames: Set<String>

  public init(allowedRepositoryNames: Set<String>) {
    self.allowedRepositoryNames = allowedRepositoryNames
  }

  public func validate(reportData: Data) throws {
    guard let report = String(data: reportData, encoding: .utf8) else {
      throw FixtureGuardViolation.invalidUTF8
    }

    if ProtectedValueDetector.containsAbsoluteOwnerHomePath(in: report) {
      throw FixtureGuardViolation.absoluteHomePath
    }

    if ProtectedValueDetector.containsToken(in: report) {
      throw FixtureGuardViolation.token
    }

    if ProtectedValueDetector.containsPrivateKey(in: report) {
      throw FixtureGuardViolation.privateKey
    }

    if ProtectedValueDetector.containsAccountIdentifier(in: report) {
      throw FixtureGuardViolation.accountIdentifier
    }

    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: reportData)
    } catch {
      throw FixtureGuardViolation.invalidJSON
    }
    try validateJSONObject(object)
  }

  private func validateJSONObject(_ object: Any) throws {
    if let dictionary = object as? [String: Any] {
      for (key, value) in dictionary {
        let normalizedKey =
          key
          .lowercased()
          .filter { $0.isLetter || $0.isNumber }

        if normalizedKey.contains("account") {
          throw FixtureGuardViolation.accountIdentifier
        }

        let repositoryKey =
          normalizedKey.contains("repository") || normalizedKey == "repo"
          || normalizedKey.hasPrefix("repoid") || normalizedKey.hasPrefix("reponame")
          || normalizedKey.hasPrefix("repourl")
        if repositoryKey, let name = value as? String,
          !allowedRepositoryNames.contains(name)
        {
          throw FixtureGuardViolation.nonFixtureRepositoryName
        }

        try validateJSONObject(value)
      }
    } else if let array = object as? [Any] {
      for value in array {
        try validateJSONObject(value)
      }
    }
  }

}

enum ProtectedValueDetector {
  private static let tokenPattern =
    #"(?:^|[^A-Za-z0-9_-])(?:github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|xox[baprs]-[A-Za-z0-9-]{16,}|sk-(?:proj-)?[A-Za-z0-9_-]{16,}|Bearer[[:space:]]+[A-Za-z0-9._-]{16,})"#
  private static let accountIdentifierPattern =
    #"(?:(?:org|acct|account|user)_[A-Za-z0-9_-]{8,})"#
  private static let privateKeyMarkers = [
    "BEGIN " + "RSA PRIVATE KEY",
    "BEGIN " + "OPENSSH PRIVATE KEY",
    "BEGIN " + "EC PRIVATE KEY",
    "BEGIN " + "DSA PRIVATE KEY",
    "BEGIN " + "PRIVATE KEY",
  ]

  static func containsToken(in value: String) -> Bool {
    containsMatch(in: value, pattern: tokenPattern)
  }

  static func containsAbsoluteOwnerHomePath(in value: String) -> Bool {
    var normalized = value
    while normalized.contains("\\/") {
      normalized = normalized.replacingOccurrences(of: "\\/", with: "/")
    }
    while normalized.contains("\\\\") {
      normalized = normalized.replacingOccurrences(of: "\\\\", with: "\\")
    }
    let homePathMarkers = [
      "/" + "Users" + "/",
      "/" + "home" + "/",
    ]
    let windowsHomePathMarker = (":\\" + "Users" + "\\").lowercased()
    return homePathMarkers.contains(where: normalized.contains)
      || normalized.lowercased().contains(windowsHomePathMarker)
  }

  static func containsProtectedValue(in value: String) -> Bool {
    containsAbsoluteOwnerHomePath(in: value)
      || containsToken(in: value)
      || containsAccountIdentifier(in: value)
      || containsPrivateKey(in: value)
  }

  static func containsAccountIdentifier(in value: String) -> Bool {
    guard let expression = try? NSRegularExpression(pattern: accountIdentifierPattern) else {
      return false
    }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    return expression.matches(in: value, range: range).contains { match in
      guard let matchRange = Range(match.range, in: value) else {
        return false
      }
      return value[matchRange].contains(where: { $0.isNumber })
    }
  }

  static func containsPrivateKey(in value: String) -> Bool {
    privateKeyMarkers.contains(where: value.contains)
  }

  private static func containsMatch(in value: String, pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
  }
}
