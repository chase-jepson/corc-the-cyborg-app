import Foundation

/// One finding a playbook has ever recorded (plan §3.7). Resolved findings are kept.
public struct LedgerFinding: Codable, Equatable, Sendable {
  /// `F-<n>`, issued by Corc, never reused.
  public let id: String
  public let status: FindingStatus
  public let severity: FindingSeverity
  public let title: String
  public let location: String
  public let detail: String
  public let firstSeenRun: String
  public let lastSeenRun: String
  /// The run that reported it fixed; nil while open.
  public let resolvedRun: String?

  public init(
    id: String, status: FindingStatus, severity: FindingSeverity, title: String, location: String, detail: String,
    firstSeenRun: String, lastSeenRun: String, resolvedRun: String? = nil
  ) {
    self.id = id
    self.status = status
    self.severity = severity
    self.title = title
    self.location = location
    self.detail = detail
    self.firstSeenRun = firstSeenRun
    self.lastSeenRun = lastSeenRun
    self.resolvedRun = resolvedRun
  }

  /// The number in `F-<n>`; 0 for an id Corc did not issue.
  public var number: Int { FindingsLedger.number(of: id) ?? 0 }
}

/// A `ledger.json` Corc cannot extend. The run saves its report and leaves the ledger as it is.
public enum FindingsLedgerError: Error, Equatable, Sendable, CustomStringConvertible {
  case unreadable(String)

  public var description: String {
    switch self {
    case .unreadable(let reason): reason
    }
  }
}

/// A playbook's findings across runs: `ledger.json` (plan §3.1). Only a completed run with a readable
/// findings block changes it.
public struct FindingsLedger: Codable, Equatable, Sendable {
  public static let currentVersion = 1
  static let idPrefix = "F-"

  public let version: Int
  /// The highest `F-<n>` ever issued: the next new finding is n + 1, even when older ones are gone.
  public let lastIssuedNumber: Int
  public let findings: [LedgerFinding]

  public init(lastIssuedNumber: Int, findings: [LedgerFinding]) {
    version = Self.currentVersion
    self.lastIssuedNumber = lastIssuedNumber
    self.findings = findings
  }

  public static let empty = FindingsLedger(lastIssuedNumber: 0, findings: [])

  /// Open findings, newest (highest number) first: the order the prompt lists them in.
  public var openNewestFirst: [LedgerFinding] {
    findings.filter { $0.status == .open }.sorted { $0.number > $1.number }
  }

  static func id(number: Int) -> String { "\(idPrefix)\(number)" }

  /// `F-` and 1–18 ASCII digits: the only shape an id Corc gives out can have. 18 digits keep
  /// every such number inside `Int`.
  static func isWellFormedID(_ id: String) -> Bool {
    let digits = id.unicodeScalars.dropFirst(idPrefix.unicodeScalars.count)
    return id.hasPrefix(idPrefix) && (1...maximumIDDigits).contains(digits.count)
      && digits.allSatisfy { ("0"..."9").contains($0) }
  }

  static let maximumIDDigits = 18

  static func number(of id: String) -> Int? {
    guard id.hasPrefix(idPrefix), let number = Int(id.dropFirst(idPrefix.count)), number > 0 else { return nil }
    return number
  }
}
