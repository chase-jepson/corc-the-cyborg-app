import Foundation

/// How many findings landed in each section of a run (outcome `completed`, plan §3.3).
public struct FindingsCounts: Codable, Equatable, Sendable {
  public let new: Int
  public let reopened: Int
  public let stillOpen: Int
  public let resolved: Int
  public let notRechecked: Int
  public let notSent: Int

  public init(new: Int, reopened: Int, stillOpen: Int, resolved: Int, notRechecked: Int, notSent: Int) {
    self.new = new
    self.reopened = reopened
    self.stillOpen = stillOpen
    self.resolved = resolved
    self.notRechecked = notRechecked
    self.notSent = notSent
  }

  /// Open after the run: everything but Resolved. Not re-checked and Not sent stay open.
  public var open: Int { new + reopened + stillOpen + notRechecked + notSent }

  /// New and Reopened notify (D2).
  public var hasNews: Bool { new + reopened > 0 }
}

/// A run's findings sorted into sections, and the ledger after it.
public struct FindingsDiffResult: Equatable, Sendable {
  public let new: [LedgerFinding]
  public let reopened: [LedgerFinding]
  public let stillOpen: [LedgerFinding]
  public let resolved: [LedgerFinding]
  /// Sent in the prompt, not mentioned: they stay open. Unmentioned is never resolved.
  public let notRechecked: [LedgerFinding]
  /// Past the prompt's 100-item cap: they stay open.
  public let notSent: [LedgerFinding]
  /// Plain-language notes about ids the agent misused.
  public let warnings: [String]
  public let ledger: FindingsLedger

  public var counts: FindingsCounts {
    FindingsCounts(
      new: new.count, reopened: reopened.count, stillOpen: stillOpen.count, resolved: resolved.count,
      notRechecked: notRechecked.count, notSent: notSent.count)
  }
}

/// Stable ids are Corc's job, not the model's (plan §3.7, A11). The agent only reuses ids it was
/// given; anything else gets a fresh id or is ignored, with a warning.
public enum FindingsDiff {
  /// `sentIDs` are the open findings the prompt listed (`AuditPrompt.sentFindingIDs`). `pathRoots` are
  /// absolute folders a location may start with — the copy the agent read, the project — so
  /// `<copy>/App/A.swift:12` and `App/A.swift:12` are one file; locations are recorded relative.
  public static func diff(
    ledger: FindingsLedger, reported: [ReportedFinding], sentIDs: Set<String>, runID: String,
    pathRoots: [String] = []
  ) throws -> FindingsDiffResult {
    var sorter = Sorter(ledger: ledger, runID: runID, pathRoots: pathRoots)
    // Explicit ids first, so a fingerprint never takes an id the agent named.
    for finding in reported where finding.id != nil { sorter.sortWithID(finding) }
    for finding in reported where finding.id == nil { sorter.sortWithoutID(finding) }
    guard !sorter.isOutOfIDs else { throw FindingsLedgerError.unreadable(outOfIDs) }
    return sorter.result(sentIDs: sentIDs)
  }

  static let outOfIDs = "The findings ledger has an id too large to add another. It was edited by hand."

  // MARK: Fingerprint

  /// Same file + same normalized title.
  static func fingerprint(location: String, title: String, pathRoots: [String] = []) -> String {
    file(of: location, pathRoots: pathRoots) + "\n" + normalizedTitle(title)
  }

  /// The marks a model wraps a path in: backticks, straight and curly quotes, and spaces.
  private static let wrapping = CharacterSet(charactersIn: "`\"'\u{2018}\u{2019}\u{201C}\u{201D}").union(.whitespaces)

  /// Line decorations at the end of a location, removed one at a time until none is left.
  private static let lineSuffixes = [
    #"\s*\([^()]*\)$"#,  // (line 14), (lines 3-9), (in init)
    #"[,:;]?\s*(?<![A-Za-z])lines?\s+[0-9]+(\s*[-\x{2013}]\s*[0-9]+)?$"#,  // , line 14 / lines 3-9; not "deadline 3"
    #"(:|#L)[0-9]+(-L?[0-9]+)?$"#,  // :14, :14-30, #L14-L30 (twice for :14:5)
  ]

  /// The location unwrapped from quote marks and without a leading `pathRoots` folder; the line part
  /// stays.
  static func relative(_ location: String, pathRoots: [String]) -> String {
    let unwrapped = location.trimmingCharacters(in: wrapping)
    let prefixes = pathRoots.filter { !$0.isEmpty }.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    guard let root = prefixes.first(where: unwrapped.hasPrefix) else { return unwrapped }
    return String(unwrapped.dropFirst(root.count))
  }

  /// The file part of a location, whatever the model decorated it with: `./App/A.swift:12-30`,
  /// "`App/A.swift:14`", `App/A.swift (line 14)`, `App/A.swift, lines 3-9` → `App/A.swift`.
  static func file(of location: String, pathRoots: [String] = []) -> String {
    var path = relative(location, pathRoots: pathRoots)
    var previous = ""
    while path != previous {
      previous = path
      path = path.trimmingCharacters(in: wrapping)
      if path.hasPrefix("./") { path.removeFirst(2) }
      for pattern in lineSuffixes {
        if let suffix = path.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
          path.removeSubrange(suffix)
        }
      }
    }
    return path
  }

  /// Lowercased words: "Unbounded  cache!" → "unbounded cache".
  static func normalizedTitle(_ title: String) -> String {
    title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
  }

  // MARK: Sorting

  private struct Sorter {
    let original: FindingsLedger
    let runID: String
    let pathRoots: [String]
    var lastIssued: Int
    /// The next id would pass `Int.max`: only a hand-edited ledger gets here. No trap.
    var isOutOfIDs = false
    var claimed = Set<String>()
    var changed: [String: LedgerFinding] = [:]
    var new: [LedgerFinding] = []
    var reopened: [LedgerFinding] = []
    var stillOpen: [LedgerFinding] = []
    var resolved: [LedgerFinding] = []
    var warnings: [String] = []

    init(ledger: FindingsLedger, runID: String, pathRoots: [String]) {
      original = ledger
      self.runID = runID
      self.pathRoots = pathRoots
      // Never below an id the ledger holds, even if its counter was restored or edited: ids are
      // never reused.
      lastIssued = max(0, ledger.lastIssuedNumber, ledger.findings.map(\.number).max() ?? 0)
    }

    mutating func sortWithID(_ finding: ReportedFinding) {
      guard let id = finding.id else { return }
      guard let known = original.findings.first(where: { $0.id == id }) else {
        return addNew(finding, because: "\(id) is not one of this playbook's findings")
      }
      let reportedFile = FindingsDiff.file(of: finding.location, pathRoots: pathRoots)
      let knownFile = FindingsDiff.file(of: known.location, pathRoots: pathRoots)
      guard reportedFile == knownFile else {
        let files = (PlainText.cleaned(reportedFile), PlainText.cleaned(knownFile))
        return addNew(finding, because: "\(id) was reported for \(files.0), but it is recorded for \(files.1)")
      }
      claim(known, as: finding)
    }

    /// No id: the oldest open finding with the same fingerprint that no other entry claimed. An id
    /// that is not an F-number is New, with a warning that never repeats it.
    mutating func sortWithoutID(_ finding: ReportedFinding) {
      guard !finding.hasUnusableID else {
        return addNew(finding, because: "A finding's id is not one Corc gave out")
      }
      let print = FindingsDiff.fingerprint(location: finding.location, title: finding.title, pathRoots: pathRoots)
      let match = original.findings
        .filter { $0.status == .open && !claimed.contains($0.id) && fingerprint(of: $0) == print }
        .min { $0.number < $1.number }
      guard let match else { return addNew(finding, because: nil) }
      claim(match, as: finding)
    }

    private func fingerprint(of known: LedgerFinding) -> String {
      FindingsDiff.fingerprint(location: known.location, title: known.title, pathRoots: pathRoots)
    }

    private mutating func claim(_ known: LedgerFinding, as finding: ReportedFinding) {
      claimed.insert(known.id)
      switch (known.status, finding.status) {
      case (.open, .open):
        stillOpen.append(record(known, reportedAs: finding))
      case (.open, .resolved):
        resolved.append(record(known, reportedAs: finding))
      case (.resolved, .open):
        reopened.append(record(known, reportedAs: finding))
      case (.resolved, .resolved):
        _ = record(known, reportedAs: finding)
      }
    }

    /// The finding after this run: an open report refreshes its text; a resolved report keeps the
    /// text it had while open.
    private mutating func record(_ known: LedgerFinding, reportedAs finding: ReportedFinding) -> LedgerFinding {
      let isOpen = finding.status == .open
      let updated = LedgerFinding(
        id: known.id, status: finding.status,
        severity: isOpen ? finding.severity : known.severity,
        title: isOpen ? finding.title : known.title,
        location: isOpen ? FindingsDiff.relative(finding.location, pathRoots: pathRoots) : known.location,
        detail: isOpen ? finding.detail : known.detail,
        firstSeenRun: known.firstSeenRun, lastSeenRun: runID,
        resolvedRun: isOpen ? nil : (known.resolvedRun ?? runID))
      changed[known.id] = updated
      return updated
    }

    /// A new finding gets the next id. A finding reported resolved that Corc never recorded open
    /// is ignored: it cannot be new.
    private mutating func addNew(_ finding: ReportedFinding, because reason: String?) {
      guard finding.status == .open else {
        let what = reason ?? "\u{201C}\(PlainText.cleaned(finding.title))\u{201D} has no id and matches no open finding"
        warnings.append("\(what). It was reported resolved, so it is ignored.")
        return
      }
      let (next, overflow) = lastIssued.addingReportingOverflow(1)
      guard !overflow else {
        isOutOfIDs = true
        return
      }
      lastIssued = next
      let id = FindingsLedger.id(number: lastIssued)
      new.append(
        LedgerFinding(
          id: id, status: .open, severity: finding.severity, title: finding.title,
          location: FindingsDiff.relative(finding.location, pathRoots: pathRoots),
          detail: finding.detail, firstSeenRun: runID, lastSeenRun: runID))
      if let reason { warnings.append("\(reason). It is recorded as new finding \(id).") }
    }

    func result(sentIDs: Set<String>) -> FindingsDiffResult {
      let unmentioned = original.findings.filter { $0.status == .open && !claimed.contains($0.id) }
      return FindingsDiffResult(
        new: new, reopened: reopened, stillOpen: stillOpen, resolved: resolved,
        notRechecked: unmentioned.filter { sentIDs.contains($0.id) },
        notSent: unmentioned.filter { !sentIDs.contains($0.id) },
        warnings: warnings,
        ledger: FindingsLedger(
          lastIssuedNumber: lastIssued, findings: original.findings.map { changed[$0.id] ?? $0 } + new))
    }
  }
}
