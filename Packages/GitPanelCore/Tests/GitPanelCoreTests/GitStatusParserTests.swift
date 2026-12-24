import XCTest
@testable import GitPanelCore

/// Fixtures below are byte-for-byte real `git status --porcelain=v2 --branch -z` output, captured
/// from a scratch repo (not hand-written) — see the session transcript for the exact repro commands.
/// `fixture(_:)` reassembles the NUL-delimited wire format from readable per-record strings.
final class GitStatusParserTests: XCTestCase {

  private func fixture(_ records: [String]) -> Data {
    var data = Data()
    for record in records {
      data.append(record.data(using: .utf8)!)
      data.append(0)
    }
    return data
  }

  // Real capture: added.txt (staged new file), deleted.txt (staged deletion), modified.txt
  // (unstaged-only edit), old.txt -> renamed.txt (staged rename, R100), staged.txt (staged edit),
  // untracked.txt (untracked). Branch main, upstream origin/main, ahead 1 behind 1.
  private let mixedFixture = [
    "# branch.oid 0bae27670faec437ceddbb71a191a0265d57699d",
    "# branch.head main",
    "# branch.upstream origin/main",
    "# branch.ab +1 -1",
    "1 A. N... 000000 100644 100644 0000000000000000000000000000000000000000 fa49b077972391ad58037050f2a75f74e3671e92 added.txt",
    "1 D. N... 100644 000000 000000 c4cfc9a3d30b3fdf780d4928a384514895ea0306 0000000000000000000000000000000000000000 deleted.txt",
    "1 .M N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc a29bdeb434d874c9b1d8969c40c42161b03fafdc modified.txt",
    "2 R. N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc a29bdeb434d874c9b1d8969c40c42161b03fafdc R100 renamed.txt",
    "old.txt",
    "1 M. N... 100644 100644 100644 a29bdeb434d874c9b1d8969c40c42161b03fafdc 980bcabd27e64e04dd0be9baf161189d6ca6c71e staged.txt",
    "? untracked.txt",
  ]

  // Real capture: a merge conflict (git merge with both sides editing the same line). No upstream
  // configured on this repo, so branch.upstream / branch.ab are absent entirely.
  private let conflictFixture = [
    "# branch.oid bac1e60b405498c0c1b379d5816d158004174354",
    "# branch.head main",
    "u UU N... 100644 100644 100644 100644 df967b96a579e45a18b8251732d16804b2e56a55 065e9d1c71aa492e9588ac906ff84e1b552aa388 8647c5d0268eabfbfb6bc65b30678570c2df4583 conflict.txt",
  ]

  func testParsesBranchHeaderWithUpstreamAndAheadBehind() {
    let snapshot = GitStatusParser.parse(fixture(mixedFixture))
    XCTAssertEqual(snapshot.branch.oid, "0bae27670faec437ceddbb71a191a0265d57699d")
    XCTAssertEqual(snapshot.branch.headName, "main")
    XCTAssertEqual(snapshot.branch.upstream, "origin/main")
    XCTAssertEqual(snapshot.branch.ahead, 1)
    XCTAssertEqual(snapshot.branch.behind, 1)
  }

  func testBranchHeaderDefaultsWhenNoUpstreamConfigured() {
    let snapshot = GitStatusParser.parse(fixture(conflictFixture))
    XCTAssertNil(snapshot.branch.upstream)
    XCTAssertEqual(snapshot.branch.ahead, 0)
    XCTAssertEqual(snapshot.branch.behind, 0)
  }

  func testParsesStagedAddedEntry() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .tracked(change)? = entries.first(where: { if case .tracked(let c) = $0 { return c.path == "added.txt" }; return false }) else {
      return XCTFail("added.txt not found as tracked entry")
    }
    XCTAssertEqual(change.indexStatus, .added)
    XCTAssertEqual(change.worktreeStatus, .unmodified)
    XCTAssertTrue(change.isStaged)
    XCTAssertFalse(change.hasUnstagedChanges)
  }

  func testParsesStagedDeletedEntry() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .tracked(change)? = entries.first(where: { if case .tracked(let c) = $0 { return c.path == "deleted.txt" }; return false }) else {
      return XCTFail("deleted.txt not found as tracked entry")
    }
    XCTAssertEqual(change.indexStatus, .deleted)
    XCTAssertEqual(change.worktreeStatus, .unmodified)
  }

  func testParsesUnstagedOnlyModifiedEntry() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .tracked(change)? = entries.first(where: { if case .tracked(let c) = $0 { return c.path == "modified.txt" }; return false }) else {
      return XCTFail("modified.txt not found as tracked entry")
    }
    XCTAssertEqual(change.indexStatus, .unmodified)
    XCTAssertEqual(change.worktreeStatus, .modified)
    XCTAssertFalse(change.isStaged)
    XCTAssertTrue(change.hasUnstagedChanges)
  }

  func testParsesStagedModifiedEntry() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .tracked(change)? = entries.first(where: { if case .tracked(let c) = $0 { return c.path == "staged.txt" }; return false }) else {
      return XCTFail("staged.txt not found as tracked entry")
    }
    XCTAssertEqual(change.indexStatus, .modified)
    XCTAssertEqual(change.worktreeStatus, .unmodified)
    XCTAssertTrue(change.isStaged)
  }

  func testParsesRenameEntryWithOriginalPathAndScore() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .tracked(change)? = entries.first(where: { if case .tracked(let c) = $0 { return c.path == "renamed.txt" }; return false }) else {
      return XCTFail("renamed.txt not found as tracked entry")
    }
    XCTAssertEqual(change.indexStatus, .renamed)
    XCTAssertEqual(change.originalPath, "old.txt")
    XCTAssertEqual(change.renameScore, 100)
  }

  func testParsesUntrackedEntry() {
    let entries = GitStatusParser.parse(fixture(mixedFixture)).entries
    guard case let .untracked(path)? = entries.first(where: { if case .untracked = $0 { return true }; return false }) else {
      return XCTFail("untracked.txt not found")
    }
    XCTAssertEqual(path, "untracked.txt")
  }

  func testMixedFixtureEntryCount() {
    XCTAssertEqual(GitStatusParser.parse(fixture(mixedFixture)).entries.count, 6)
  }

  func testParsesUnmergedConflictEntry() {
    let entries = GitStatusParser.parse(fixture(conflictFixture)).entries
    guard case let .tracked(change)? = entries.first else {
      return XCTFail("expected one tracked entry")
    }
    XCTAssertEqual(change.path, "conflict.txt")
    XCTAssertEqual(change.indexStatus, .updatedButUnmerged)
    XCTAssertEqual(change.worktreeStatus, .updatedButUnmerged)
    XCTAssertTrue(change.isUnmerged)
  }

  func testEmptyStatusProducesNoEntries() {
    let snapshot = GitStatusParser.parse(fixture(["# branch.oid abc123", "# branch.head main"]))
    XCTAssertTrue(snapshot.entries.isEmpty)
  }
}
