import PlaybookCore
import XCTest

/// Plan §3.6 — PB1 issue 8. The prompt text is pinned; the open-findings list is capped at 100,
/// newest first; the whole prompt at 400 KB.
final class AuditPromptTests: XCTestCase {
  private let commit = "0123456789abcdef0123456789abcdef01234567"

  private func playbook(target: String? = nil, body: String = "Read the code as if you must scale it.") throws
    -> PlaybookDefinition
  {
    let targetLine = target.map { "target: \($0)\n" } ?? ""
    return try PlaybookParser.parse(
      id: "architecture",
      text: "---\nrole: Senior system-design architect\n\(targetLine)schedule: manual\n---\n\(body)\n")
  }

  private func open(_ number: Int, title: String = "Finding", location: String = "App/A.swift:1") -> LedgerFinding {
    LedgerFinding(
      id: "F-\(number)", status: .open, severity: .medium, title: "\(title) \(number)", location: location,
      detail: "Detail.", firstSeenRun: "r", lastSeenRun: "r")
  }

  /// ⟲ The whole text, pinned.
  func testThePromptTextIsPinned() throws {
    let ledger = FindingsLedger(
      lastIssuedNumber: 12,
      findings: [
        open(3, title: "Unbounded\ncache", location: "Packages/A/Cache.swift:12"),
        LedgerFinding(
          id: "F-7", status: .resolved, severity: .low, title: "Fixed", location: "x", detail: "", firstSeenRun: "r",
          lastSeenRun: "r", resolvedRun: "r"),
        LedgerFinding(
          id: "F-12", status: .open, severity: .high, title: "Global lock", location: "App/Sources/AppModel.swift:40",
          detail: "", firstSeenRun: "r", lastSeenRun: "r"),
      ])

    let prompt = try AuditPrompt.build(
      playbook: try playbook(target: "Packages/, App/"), commit: commit,
      referenceFiles: [ReferenceFile(name: "scale.md", text: "Target: 10x users.")], ledger: ledger)

    XCTAssertEqual(
      prompt.text,
      """
      Role: Senior system-design architect

      This is a read-only audit of a disposable copy of the repository at commit \
      0123456789abcdef0123456789abcdef01234567. Do not edit, create or delete files. If a tool is refused, \
      continue without it.

      Focus on these paths: Packages/, App/

      ## The job

      ```
      Read the code as if you must scale it.
      ```

      ## Reference files

      ### scale.md

      ```
      Target: 10x users.
      ```

      ## Open findings from earlier runs

      - F-12 (high) Global lock — App/Sources/AppModel.swift:40
      - F-3 (medium) Unbounded cache 3 — Packages/A/Cache.swift:12

      ## Your answer

      End your reply with a Markdown report, then exactly one block:
      ```playbook-findings
      {"version":1,"findings":[
       {"id":"F-12" or null,"status":"open"|"resolved","severity":"high"|"medium"|"low",
        "title":"…","location":"path/to/file:line","detail":"…"}]}
      ```
      Reuse an id from the open list when it is the same issue. Mark "resolved" only if you checked that \
      it is fixed. Use null for a new finding.

      """)
    XCTAssertEqual(prompt.sentFindingIDs, ["F-12", "F-3"])
    XCTAssertEqual(prompt.notSentFindingIDs, [])
  }

  func testAWholeRepositoryPlaybookWithNothingOpenHasNoReferenceSection() throws {
    let prompt = try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [], ledger: .empty)

    XCTAssertTrue(prompt.text.contains("\n\nLook at the whole repository.\n\n## The job\n"))
    XCTAssertTrue(prompt.text.contains("## Open findings from earlier runs\n\nNone.\n\n## Your answer"))
    XCTAssertFalse(prompt.text.contains("## Reference files"))
  }

  /// The prompt's example block is an echo the findings parser must pass over: a report that only
  /// echoes it is still read by its own last block.
  func testTheContractEchoIsNotReadAsFindings() throws {
    let prompt = try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [], ledger: .empty)

    guard case .unreadable = FindingsBlock.parse(report: prompt.text) else {
      return XCTFail("the contract example must not parse as a findings block")
    }
  }

  /// ⟲ LOW-6: an unclosed fence in the job or a reference file cannot swallow the sections after it.
  /// Each is wrapped in a fence longer than any backtick run inside it, so the pinned "## Your answer"
  /// stays outside every fence.
  func testAnUnclosedFenceCannotSwallowTheAnswerSection() throws {
    let body = "Look at this:\n```swift\nlet x = 1\n"
    let reference = ReferenceFile(name: "notes.md", text: "````\nunclosed four")

    let prompt = try AuditPrompt.build(
      playbook: try playbook(body: body), commit: commit, referenceFiles: [reference], ledger: .empty)

    XCTAssertEqual(headingsOutsideFences(prompt.text), ["## The job", "## Reference files", "### notes.md",
      "## Open findings from earlier runs", "## Your answer"])
    XCTAssertTrue(prompt.text.contains("\n`````\n````\nunclosed four\n`````\n"))
  }

  /// The Markdown headings a reader sees: lines starting with `#` outside any backtick fence. A fence
  /// closes only on a line of backticks at least as long as the one that opened it (CommonMark).
  private func headingsOutsideFences(_ text: String) -> [String] {
    var openFence = 0
    var headings: [String] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let ticks = line.prefix { $0 == "`" }.count
      if openFence == 0, ticks >= 3 {
        openFence = ticks
      } else if openFence > 0, ticks >= openFence, line.allSatisfy({ $0 == "`" }) {
        openFence = 0
      } else if openFence == 0, line.hasPrefix("#") {
        headings.append(String(line))
      }
    }
    return headings
  }

  /// ⟲ At most 100 open findings, newest first; the rest are Not sent.
  func testTheOpenFindingsListIsCappedAtOneHundredNewestFirst() throws {
    let ledger = FindingsLedger(lastIssuedNumber: 105, findings: (1...105).map { open($0) })

    let prompt = try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [], ledger: ledger)

    XCTAssertEqual(prompt.sentFindingIDs.count, 100)
    XCTAssertEqual(prompt.sentFindingIDs.first, "F-105")
    XCTAssertEqual(prompt.sentFindingIDs.last, "F-6")
    XCTAssertEqual(prompt.notSentFindingIDs, ["F-5", "F-4", "F-3", "F-2", "F-1"])
    XCTAssertTrue(prompt.text.contains("- F-6 (medium)"))
    XCTAssertFalse(prompt.text.contains("- F-5 (medium)"))
  }

  /// MED-1: what an agent can put into later prompts is bounded. 100 open findings at the byte caps
  /// still leave most of the 400 KB for the playbook itself.
  func testAFullOpenListAtTheCapsStillFitsThePrompt() throws {
    let findings = (1...AuditPrompt.openFindingsLimit).map { number in
      LedgerFinding(
        id: "F-\(number)", status: .open, severity: .high,
        title: String(repeating: "t", count: FindingsBlock.maximumTitleBytes),
        location: String(repeating: "l", count: FindingsBlock.maximumLocationBytes),
        detail: String(repeating: "d", count: FindingsBlock.maximumDetailBytes), firstSeenRun: "r", lastSeenRun: "r")
    }
    let ledger = FindingsLedger(lastIssuedNumber: findings.count, findings: findings)

    let prompt = try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [], ledger: ledger)

    XCTAssertLessThan(prompt.text.utf8.count, 64 * 1024)
  }

  /// ⟲ Over 400 KB fails the run with the reason.
  func testAPromptOverFourHundredKBFails() throws {
    let big = ReferenceFile(name: "big.md", text: String(repeating: "x", count: AuditPrompt.byteLimit))

    XCTAssertThrowsError(
      try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [big], ledger: .empty)
    ) { error in
      guard case .tooLarge(let bytes) = error as? AuditPromptError else { return XCTFail("\(error)") }
      XCTAssertGreaterThan(bytes, AuditPrompt.byteLimit)
    }
    XCTAssertEqual(AuditPrompt.byteLimit, 409_600)
    let fits = ReferenceFile(name: "big.md", text: String(repeating: "x", count: 300 * 1024))
    XCTAssertNoThrow(try AuditPrompt.build(playbook: try playbook(), commit: commit, referenceFiles: [fits], ledger: .empty))
  }
}
