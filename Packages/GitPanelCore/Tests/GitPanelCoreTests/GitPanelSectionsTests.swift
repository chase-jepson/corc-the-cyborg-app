import XCTest
@testable import GitPanelCore

/// Reuses the same real porcelain-v2 fixtures as GitStatusParserTests (see that file's header
/// comment for provenance) — this suite tests the grouping built ON TOP of the parser, not parsing
/// itself. One record ("partial.txt", XY "MM") is synthesized rather than captured — a
/// simultaneously staged-and-worktree-modified file — since the wire format itself is already
/// proven by the real fixtures in GitStatusParserTests; this just needs a format-valid input to
/// exercise the "appears in both staged and unstaged" aggregation rule.
final class GitPanelSectionsTests: XCTestCase {

  private func fixture(_ records: [String]) -> Data {
    var data = Data()
    for record in records {
      data.append(record.data(using: .utf8)!)
      data.append(0)
    }
    return data
  }

  private let mixedFixture = [
    "# branch.oid 0bae27670faec437ceddbb71a191a0265d57699d",
    "# branch.head main",
    "1 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 fa49b077972391ad58037050f2a75f74e3671e92 added.txt",
    "1 D. N... 100644 000000 000000 c4cfc9a3d30b3fdf780d4928a384514895ea0306 0000000000000000000000000000000000000000 deleted.txt",
    "1 .M N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc a29bdeb434d874c9b1d8969c40c42161b03fafdc modified.txt",
    "2 R. N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc a29bdeb434d874c9b1d8969c40c42161b03fafdc R100 renamed.txt",
    "old.txt",
    "1 MM N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc 980bcabd27e64e04dd0be9baf161189d6ca6c71e partial.txt",
    "? untracked.txt",
  ]

  private let conflictFixture = [
    "# branch.oid bac1e60b405498c0c1b379d5816d158004174354",
    "# branch.head main",
    "u UU N... 100644 100644 100644 100644 df967b96a579e45a18b8251732d16804b2e56a55 065e9d1c71aa492e9588ac906ff84e1b552aa388 8647c5d0268eabfbfb6bc65b30678570c2df4583 conflict.txt",
  ]

  func testStagedSectionContainsOnlyIndexChangedEntries() {
    let sections = GitPanelSections.build(from: GitStatusParser.parse(fixture(mixedFixture)))
    XCTAssertEqual(Set(sections.staged.map(\.path)), ["added.txt", "deleted.txt", "renamed.txt", "partial.txt"])
  }

  func testUnstagedSectionContainsOnlyWorktreeChangedEntries() {
    let sections = GitPanelSections.build(from: GitStatusParser.parse(fixture(mixedFixture)))
    XCTAssertEqual(Set(sections.unstaged.map(\.path)), ["modified.txt", "partial.txt"])
  }

  func testPartiallyStagedFileAppearsInBothStagedAndUnstaged() {
    let sections = GitPanelSections.build(from: GitStatusParser.parse(fixture(mixedFixture)))
    XCTAssertTrue(sections.staged.contains { $0.path == "partial.txt" })
    XCTAssertTrue(sections.unstaged.contains { $0.path == "partial.txt" })
  }

  func testUntrackedSection() {
    let sections = GitPanelSections.build(from: GitStatusParser.parse(fixture(mixedFixture)))
    XCTAssertEqual(sections.untracked, ["untracked.txt"])
  }

  func testConflictedFileExcludedFromStagedAndUnstaged() {
    let sections = GitPanelSections.build(from: GitStatusParser.parse(fixture(conflictFixture)))
    XCTAssertEqual(sections.conflicted.map(\.path), ["conflict.txt"])
    XCTAssertTrue(sections.staged.isEmpty)
    XCTAssertTrue(sections.unstaged.isEmpty)
  }

  func testEmptySnapshotProducesEmptySections() {
    let sections = GitPanelSections.build(from: GitStatusSnapshot(branch: GitBranchStatus(), entries: []))
    XCTAssertTrue(sections.staged.isEmpty)
    XCTAssertTrue(sections.unstaged.isEmpty)
    XCTAssertTrue(sections.untracked.isEmpty)
    XCTAssertTrue(sections.conflicted.isEmpty)
  }

  // MARK: isClean — the "No Changes" state

  private func sections(_ records: [String]) -> GitPanelSections {
    GitPanelSections.build(from: GitStatusParser.parse(fixture(["# branch.head main"] + records)))
  }

  func testNoEntriesIsClean() {
    XCTAssertTrue(sections([]).isClean)
  }

  func testAConflictedFileAloneIsNotClean() {
    let conflicted = GitPanelSections.build(from: GitStatusParser.parse(fixture(conflictFixture)))
    XCTAssertFalse(conflicted.conflicted.isEmpty)
    XCTAssertFalse(conflicted.isClean)
  }

  func testAStagedFileAloneIsNotClean() {
    XCTAssertFalse(sections([
      "1 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 fa49b077972391ad58037050f2a75f74e3671e92 added.txt",
    ]).isClean)
  }

  func testAnUnstagedFileAloneIsNotClean() {
    XCTAssertFalse(sections([
      "1 .M N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc a29bdeb434d874c9b1d8969c40c42161b03fafdc modified.txt",
    ]).isClean)
  }

  func testAnUntrackedFileAloneIsNotClean() {
    XCTAssertFalse(sections(["? untracked.txt"]).isClean)
  }
}
