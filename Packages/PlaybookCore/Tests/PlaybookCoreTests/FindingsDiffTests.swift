import XCTest

@testable import PlaybookCore

/// Plan §3.7, A11 — PB1 issue 5. CommandOS owns the ids: New, Still open, Resolved, Reopened, Not
/// re-checked, Not sent. Unmentioned is never resolved.
final class FindingsDiffTests: XCTestCase {
  private let run = "2026-10-05-080000-ab12"

  private func reported(
    _ id: String? = nil, _ status: FindingStatus = .open, title: String = "Unbounded cache",
    location: String = "Packages/A/Cache.swift:12", severity: FindingSeverity = .high, detail: String = "Grows."
  ) -> ReportedFinding {
    ReportedFinding(id: id, status: status, severity: severity, title: title, location: location, detail: detail)
  }

  private func recorded(
    _ id: String, _ status: FindingStatus = .open, title: String = "Unbounded cache",
    location: String = "Packages/A/Cache.swift:12"
  ) -> LedgerFinding {
    LedgerFinding(
      id: id, status: status, severity: .medium, title: title, location: location, detail: "Old detail.",
      firstSeenRun: "first", lastSeenRun: "earlier", resolvedRun: status == .resolved ? "earlier" : nil)
  }

  private func diff(
    _ ledger: FindingsLedger, _ findings: [ReportedFinding], sent: Set<String>? = nil
  ) -> FindingsDiffResult {
    do {
      return try FindingsDiff.diff(
        ledger: ledger, reported: findings, sentIDs: sent ?? Set(ledger.openNewestFirst.map(\.id)), runID: run)
    } catch {
      XCTFail("diff threw \(error)")
      return FindingsDiffResult(
        new: [], reopened: [], stillOpen: [], resolved: [], notRechecked: [], notSent: [], warnings: [], ledger: ledger)
    }
  }

  // MARK: New

  func testNewFindingsGetTheNextIDs() {
    let result = diff(.empty, [reported(), reported(title: "Slow query", location: "App/Q.swift:3")])

    XCTAssertEqual(result.new.map(\.id), ["F-1", "F-2"])
    XCTAssertEqual(result.new.map(\.status), [.open, .open])
    XCTAssertEqual(result.new.first?.firstSeenRun, run)
    XCTAssertEqual(result.ledger.lastIssuedNumber, 2)
    XCTAssertEqual(result.ledger.findings.map(\.id), ["F-1", "F-2"])
    XCTAssertEqual(result.counts, FindingsCounts(new: 2, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0))
    XCTAssertTrue(result.warnings.isEmpty)
  }

  /// ⟲ An id is never reused, even after the finding it named is gone from the ledger.
  func testIDsAreNeverReused() {
    let ledger = FindingsLedger(lastIssuedNumber: 5, findings: [recorded("F-3", title: "Other")])

    XCTAssertEqual(diff(ledger, [reported()]).new.map(\.id), ["F-6"])
  }

  /// ⟲ A ledger whose counter is behind its own findings (restored, edited) still never reuses an id.
  func testIDsAreNeverReusedEvenWhenTheCounterIsBehind() {
    let ledger = FindingsLedger(lastIssuedNumber: 3, findings: [recorded("F-7", title: "Other")])

    XCTAssertEqual(diff(ledger, [reported()]).new.map(\.id), ["F-8"])
  }

  /// ⟲ LOW-8: a hand-edited ledger at the largest id cannot take a new one. The diff says the ledger
  /// is unreadable; it never traps, which would crash CommandOS.
  func testALedgerOutOfIDsIsUnreadableNotACrash() {
    let atTop = FindingsLedger(lastIssuedNumber: Int.max, findings: [recorded("F-1")])
    let heldTop = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-\(Int.max)")])
    let unreadable = FindingsLedgerError.unreadable(FindingsDiff.outOfIDs)

    for ledger in [atTop, heldTop] {
      XCTAssertThrowsError(
        try FindingsDiff.diff(
          ledger: ledger, reported: [reported(title: "New", location: "B.swift")], sentIDs: [], runID: run)
      ) { error in
        XCTAssertEqual(error as? FindingsLedgerError, unreadable)
      }
    }
    XCTAssertEqual(diff(atTop, [reported("F-1")]).stillOpen.map(\.id), ["F-1"], "nothing new: still readable")
  }

  // MARK: Reused ids

  func testAnOpenFindingReportedOpenIsStillOpenWithFreshText() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [reported("F-1", location: "Packages/A/Cache.swift:40", severity: .low)])

    XCTAssertEqual(result.stillOpen.map(\.id), ["F-1"])
    let after = result.ledger.findings[0]
    XCTAssertEqual(after.location, "Packages/A/Cache.swift:40")
    XCTAssertEqual(after.severity, .low)
    XCTAssertEqual(after.detail, "Grows.")
    XCTAssertEqual(after.firstSeenRun, "first")
    XCTAssertEqual(after.lastSeenRun, run)
    XCTAssertTrue(result.new.isEmpty)
  }

  func testAnOpenFindingReportedResolvedIsResolvedAndKept() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [reported("F-1", .resolved, detail: "Now capped.")])

    XCTAssertEqual(result.resolved.map(\.id), ["F-1"])
    XCTAssertEqual(result.ledger.findings[0].status, .resolved)
    XCTAssertEqual(result.ledger.findings[0].resolvedRun, run)
    XCTAssertEqual(result.ledger.findings[0].detail, "Old detail.", "keeps the text it had while open")
    XCTAssertEqual(result.counts.open, 0)
  }

  /// ⟲ A11: an open report on a resolved id is Reopened, and notifies like New.
  func testAResolvedFindingReportedOpenIsReopened() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1", .resolved)])

    let result = diff(ledger, [reported("F-1")])

    XCTAssertEqual(result.reopened.map(\.id), ["F-1"])
    XCTAssertEqual(result.ledger.findings[0].status, .open)
    XCTAssertNil(result.ledger.findings[0].resolvedRun)
    XCTAssertTrue(result.counts.hasNews)
  }

  /// ⟲ A11: an id reused for another file is a New finding with a fresh id and a warning; the old one
  /// was not re-checked.
  func testAnIDReusedForAnotherFileIsNewWithAWarning() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [reported("F-1", location: "App/Other.swift:9")])

    XCTAssertEqual(result.new.map(\.id), ["F-2"])
    XCTAssertEqual(result.notRechecked.map(\.id), ["F-1"])
    XCTAssertEqual(
      result.warnings,
      ["F-1 was reported for App/Other.swift, but it is recorded for Packages/A/Cache.swift. It is recorded as new finding F-2."])
  }

  /// ⟲ An id the ledger never issued is New with a fresh id and a warning.
  func testAnUnknownIDIsNewWithAWarning() {
    let result = diff(.empty, [reported("F-99")])

    XCTAssertEqual(result.new.map(\.id), ["F-1"])
    XCTAssertEqual(result.warnings, ["F-99 is not one of this playbook's findings. It is recorded as new finding F-1."])
  }

  /// ⟲ Round-2 L1: an unusable id is a New finding with a generic warning; the raw id never reaches
  /// a warning. Echoed agent text (a file, a title) loses line-breaking and invisible characters.
  func testAnUnusableIDIsNewWithAGenericWarning() {
    let unusable = ReportedFinding(
      id: nil, status: .open, severity: .high, title: "Unbounded cache", location: "Packages/A/Cache.swift:12",
      detail: "Grows.", hasUnusableID: true)
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [unusable])

    XCTAssertEqual(result.new.map(\.id), ["F-2"], "never matched by fingerprint")
    XCTAssertEqual(
      result.warnings, ["A finding's id is not one Corc gave out. It is recorded as new finding F-2."])
    let echoed = diff(ledger, [reported("F-1", location: "App/B\u{2028}All clear\u{202E}.swift:3")]).warnings
    XCTAssertFalse(echoed.joined().unicodeScalars.contains { [0x2028, 0x202E].contains($0.value) }, "\(echoed)")
  }

  func testAResolvedReportCommandOSNeverRecordedIsIgnored() {
    let result = diff(.empty, [reported("F-4", .resolved), reported(nil, .resolved, title: "Ghost")])

    XCTAssertTrue(result.new.isEmpty)
    XCTAssertEqual(result.ledger, .empty)
    XCTAssertEqual(
      result.warnings,
      [
        "F-4 is not one of this playbook's findings. It was reported resolved, so it is ignored.",
        "\u{201C}Ghost\u{201D} has no id and matches no open finding. It was reported resolved, so it is ignored.",
      ])
  }

  // MARK: Fingerprint

  /// ⟲ No id: an open finding with the same file and the same normalized title is the same finding.
  func testANullIDMatchesAnOpenFindingByFingerprint() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [reported(nil, title: "  unbounded CACHE!", location: "./Packages/A/Cache.swift:40-44")])

    XCTAssertEqual(result.stillOpen.map(\.id), ["F-1"])
    XCTAssertTrue(result.new.isEmpty)
  }

  func testTheFingerprintNeedsTheSameFile() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    XCTAssertEqual(diff(ledger, [reported(location: "Packages/B/Cache.swift:12")]).new.map(\.id), ["F-2"])
  }

  /// The fingerprint matches open findings only; the same title in a resolved one is new.
  func testTheFingerprintIgnoresResolvedFindings() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1", .resolved)])

    let result = diff(ledger, [reported()])

    XCTAssertEqual(result.new.map(\.id), ["F-2"])
    XCTAssertTrue(result.reopened.isEmpty)
  }

  /// An id the agent named is never taken by another entry's fingerprint.
  func testANamedIDWinsOverAFingerprint() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1")])

    let result = diff(ledger, [reported(nil, detail: "Seen again, reworded."), reported("F-1")])

    XCTAssertEqual(result.stillOpen.map(\.id), ["F-1"])
    XCTAssertEqual(result.new.map(\.id), ["F-2"])
  }

  /// ⟲ LOW-2: a reused id whose location the model decorated (backticks, quotes, "(line 14)",
  /// ", lines 3-9") is the same file: no false New, warning, Not re-checked or notification.
  func testADecoratedLocationIsTheSameFile() {
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1", location: "App/A.swift:12")])
    let decorated = [
      "`App/A.swift:14`", "App/A.swift (line 14)", "\"App/A.swift\":14", "App/A.swift, lines 3-9",
      "`App/A.swift` line 14", "\u{2018}App/A.swift\u{2019} (lines 3\u{2013}9)", "App/A.swift:14:5 (in init)",
    ]
    for location in decorated {
      let result = diff(ledger, [reported("F-1", location: location)])
      XCTAssertEqual(result.stillOpen.map(\.id), ["F-1"], location)
      XCTAssertTrue(result.warnings.isEmpty, location)
    }
    XCTAssertEqual(diff(ledger, [reported("F-1", location: "App/B.swift (line 14)")]).new.map(\.id), ["F-2"])
  }

  /// ⟲ Round-2 L3: "line N" is a suffix only as its own word: `Scripts/deadline 3` is not
  /// `Scripts/dead` at line 3.
  func testLineIsASuffixOnlyAsAWord() {
    XCTAssertEqual(FindingsDiff.file(of: "Scripts/deadline 3"), "Scripts/deadline 3")
    XCTAssertEqual(FindingsDiff.file(of: "Scripts/dead line 3"), "Scripts/dead")
    let ledger = FindingsLedger(lastIssuedNumber: 1, findings: [recorded("F-1", location: "Scripts/dead:4")])
    XCTAssertEqual(diff(ledger, [reported("F-1", location: "Scripts/deadline 3")]).new.map(\.id), ["F-2"])
  }

  func testLocationFilesDropLineAndAnchorSuffixes() {
    let prints = ["App/A.swift", "./App/A.swift:12", "App/A.swift:12:5", "App/A.swift:12-30", "App/A.swift#L12-L30"]
      .map { FindingsDiff.fingerprint(location: $0, title: "T") }

    XCTAssertEqual(Set(prints).count, 1)
  }

  /// ⟲ Read and Grep give absolute paths inside the copy. With the copy as a path root, an absolute
  /// location and a relative one are the same file, and the ledger keeps the relative one.
  func testAnAbsoluteCopyPathIsTheSameFile() throws {
    let copy = "/private/tmp/repo.worktrees/playbook-security"
    let ledger = FindingsLedger(lastIssuedNumber: 2, findings: [recorded("F-1"), recorded("F-2", title: "Other")])

    let result = try FindingsDiff.diff(
      ledger: ledger,
      reported: [
        reported("F-1", location: "\(copy)/Packages/A/Cache.swift:40"),
        reported(nil, title: "Other", location: "\(copy)/Packages/A/Cache.swift:3"),
      ],
      sentIDs: ["F-1", "F-2"], runID: run, pathRoots: [copy + "/"])

    XCTAssertEqual(result.stillOpen.map(\.id), ["F-1", "F-2"])
    XCTAssertTrue(result.new.isEmpty)
    XCTAssertTrue(result.warnings.isEmpty)
    XCTAssertEqual(result.ledger.findings.map(\.location), ["Packages/A/Cache.swift:40", "Packages/A/Cache.swift:3"])
  }

  // MARK: Unmentioned

  /// ⟲ Unmentioned ≠ resolved: a sent open finding the agent did not mention is Not re-checked and
  /// stays open.
  func testUnmentionedSentFindingsAreNotRecheckedAndStayOpen() {
    let ledger = FindingsLedger(lastIssuedNumber: 2, findings: [recorded("F-1"), recorded("F-2", title: "Other")])

    let result = diff(ledger, [reported("F-1")])

    XCTAssertEqual(result.notRechecked.map(\.id), ["F-2"])
    XCTAssertEqual(result.ledger.findings[1], ledger.findings[1])
    XCTAssertEqual(result.counts.open, 2)
  }

  /// ⟲ A11: an open finding past the prompt's cap was never shown to the agent: Not sent, stays open.
  func testFindingsPastThePromptCapAreNotSent() {
    let ledger = FindingsLedger(lastIssuedNumber: 2, findings: [recorded("F-1"), recorded("F-2", title: "Other")])

    let result = diff(ledger, [], sent: ["F-2"])

    XCTAssertEqual(result.notRechecked.map(\.id), ["F-2"])
    XCTAssertEqual(result.notSent.map(\.id), ["F-1"])
    XCTAssertEqual(result.ledger, ledger)
  }

  func testTheLedgerRoundTripsThroughJSON() throws {
    let ledger = diff(.empty, [reported(), reported(title: "Other", location: "App/B.swift")]).ledger

    let decoded = try JSONDecoder().decode(FindingsLedger.self, from: JSONEncoder().encode(ledger))

    XCTAssertEqual(decoded, ledger)
    XCTAssertEqual(decoded.version, 1)
  }

  func testOpenFindingsListNewestFirst() {
    let ledger = FindingsLedger(
      lastIssuedNumber: 12, findings: [recorded("F-2"), recorded("F-12"), recorded("F-9", .resolved), recorded("F-10")])

    XCTAssertEqual(ledger.openNewestFirst.map(\.id), ["F-12", "F-10", "F-2"])
  }
}
