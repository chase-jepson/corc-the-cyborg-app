import XCTest
@testable import WorktreeCore

/// Review L3: what the sheet says after a removal names the real reason a branch was kept — never a
/// guess ("it may have moved"), and never "checked out" for a branch a rebase or bisect holds.
final class WorktreeRemovalOutcomeTests: XCTestCase {
  private static let removed = "Removed /private/tmp/repo.worktrees/x."

  private func message(_ outcome: WorktreeBranchOutcome) -> String {
    WorktreeRemovalOutcome(removedPath: "/private/tmp/repo.worktrees/x", branch: "cos/x", branchOutcome: outcome).message
  }

  func testKeptAndDeleted() {
    XCTAssertEqual(message(.kept), Self.removed + " The branch cos/x was kept.")
    XCTAssertEqual(message(.deleted), Self.removed + " The branch cos/x was deleted.")
  }

  /// ⟲ A rebase or bisect hold says so; "checked out" is only for a worktree that has it checked out.
  func testEachHoldElsewhereNamesItsOwnCause() {
    XCTAssertEqual(
      message(.keptBecauseInUseElsewhere(checkedOut: ["/private/tmp/a"], usedByOperation: [])),
      Self.removed + " The branch cos/x was kept: it is checked out in /private/tmp/a.")
    XCTAssertEqual(
      message(.keptBecauseInUseElsewhere(checkedOut: [], usedByOperation: ["/private/tmp/b"])),
      Self.removed + " The branch cos/x was kept: a rebase or bisect in /private/tmp/b still uses it.")
    XCTAssertEqual(
      message(.keptBecauseInUseElsewhere(checkedOut: ["/private/tmp/a"], usedByOperation: ["/private/tmp/b", "/private/tmp/c"])),
      Self.removed + " The branch cos/x was kept: it is checked out in /private/tmp/a, and a rebase or bisect in "
        + "/private/tmp/b, /private/tmp/c still uses it.")
  }

  /// ⟲ W2b's keep names the file it couldn't read and why.
  func testAStateFileThatCouldNotBeReadIsNamed() {
    XCTAssertEqual(
      message(.keptBecauseStateUnreadable(path: "/private/tmp/repo/.git/worktrees/t/rebase-merge/head-name", reason: "Permission denied")),
      Self.removed + " The branch cos/x was kept: Corc couldn't read /private/tmp/repo/.git/worktrees/t/rebase-merge/head-name"
        + " (Permission denied), so it can't tell whether a rebase or bisect still uses the branch.")
  }

  /// ⟲ A failed delete shows git's own words instead of a guess.
  func testAFailedDeleteShowsWhatGitSaid() {
    XCTAssertEqual(
      message(.keptBecauseDeleteFailed(standardError: "error: cannot lock ref 'refs/heads/cos/x': is at 1 but expected 2\n")),
      Self.removed + " The branch cos/x was kept: it couldn't be deleted safely. Git said: error: cannot lock ref "
        + "'refs/heads/cos/x': is at 1 but expected 2")
    XCTAssertEqual(
      message(.keptBecauseDeleteFailed(standardError: "")), Self.removed + " The branch cos/x was kept: it couldn't be deleted safely.")
  }
}
