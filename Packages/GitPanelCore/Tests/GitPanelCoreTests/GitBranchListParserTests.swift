import XCTest
@testable import GitPanelCore

/// Fixtures are byte-for-byte real `git branch --list --format='%(HEAD)\t%(refname:short)'`
/// output, captured from a scratch repo (see the session transcript for the exact repro commands).
final class GitBranchListParserTests: XCTestCase {

  // Real capture: two local branches, "main" checked out.
  private let normalFixture = " \tfeature/x\n*\tmain\n"

  // Real capture: `git switch --detach main` then the same list command. On a detached HEAD,
  // %(refname:short) for the HEAD row is the human display string "(HEAD detached at ...)", not a
  // real switchable branch name.
  private let detachedHeadFixture = "*\t(HEAD detached at refs/heads/main)\n \tfeature/x\n \tmain\n"

  func testParsesNonCurrentBranch() {
    let branches = GitBranchListParser.parse(normalFixture)
    XCTAssertEqual(branches.first(where: { $0.name == "feature/x" }), GitBranch(name: "feature/x", isCurrent: false))
  }

  func testParsesCurrentBranch() {
    let branches = GitBranchListParser.parse(normalFixture)
    XCTAssertEqual(branches.first(where: { $0.name == "main" }), GitBranch(name: "main", isCurrent: true))
  }

  func testNormalFixtureBranchCount() {
    XCTAssertEqual(GitBranchListParser.parse(normalFixture).count, 2)
  }

  func testDetachedHeadDisplayRowIsExcludedNotTreatedAsABranch() {
    let branches = GitBranchListParser.parse(detachedHeadFixture)
    XCTAssertEqual(branches.count, 2)
    XCTAssertFalse(branches.contains { $0.name.hasPrefix("(") })
  }

  func testDetachedHeadLeavesNoBranchMarkedCurrent() {
    let branches = GitBranchListParser.parse(detachedHeadFixture)
    XCTAssertTrue(branches.allSatisfy { !$0.isCurrent })
  }

  /// Malformed edge case: a line with no tab at all (no `%(HEAD)` field) must be skipped rather
  /// than crashing or silently misreading the whole line as a branch name.
  func testLineWithoutTabIsSkipped() {
    let branches = GitBranchListParser.parse(" \tfeature/x\ngarbage-no-tab\n*\tmain\n")
    XCTAssertEqual(Set(branches.map(\.name)), Set(["feature/x", "main"]))
  }

  func testEmptyOutputProducesNoBranches() {
    XCTAssertTrue(GitBranchListParser.parse("").isEmpty)
  }
}
