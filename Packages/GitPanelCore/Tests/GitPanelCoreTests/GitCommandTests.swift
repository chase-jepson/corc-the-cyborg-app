import XCTest
@testable import GitPanelCore

final class GitCommandTests: XCTestCase {
  func testStatus() {
    XCTAssertEqual(GitCommand.status(), ["--no-optional-locks", "status", "--porcelain=v2", "--branch", "-z"])
  }

  func testDiffUnstaged() {
    XCTAssertEqual(GitCommand.diff(path: "a.txt", staged: false), ["diff", "--no-relative", "--", ":(top,literal)a.txt"])
  }

  func testDiffStaged() {
    XCTAssertEqual(GitCommand.diff(path: "a.txt", staged: true), ["diff", "--no-relative", "--cached", "--", ":(top,literal)a.txt"])
  }

  func testStageMultiplePaths() {
    XCTAssertEqual(GitCommand.stage(["a.txt", "b.txt"]), ["add", "--", ":(top,literal)a.txt", ":(top,literal)b.txt"])
  }

  func testUnstageMultiplePaths() {
    XCTAssertEqual(GitCommand.unstage(["a.txt", "b.txt"]), ["reset", "--", ":(top,literal)a.txt", ":(top,literal)b.txt"])
  }

  func testCommitUsesStdinNotDashM() {
    XCTAssertEqual(GitCommand.commit(), ["commit", "-F", "-"])
  }

  func testPushWithoutUpstream() {
    XCTAssertEqual(GitCommand.push(setUpstream: false), ["push"])
  }

  func testPushWithUpstreamDefaultRemoteNoBranchUsesHEAD() {
    XCTAssertEqual(GitCommand.push(setUpstream: true), ["push", "-u", "origin", "HEAD"])
  }

  func testPushWithUpstreamExplicitRemoteAndBranch() {
    XCTAssertEqual(
      GitCommand.push(setUpstream: true, remote: "upstream", branch: "feat/x"),
      ["push", "-u", "upstream", "feat/x"])
  }

  // MARK: - Branches

  func testBranchListUsesTabDelimitedHeadMarkerFormat() {
    XCTAssertEqual(GitCommand.branchList(), ["branch", "--list", "--format=%(HEAD)\t%(refname:short)"])
  }

  func testSwitchBranch() {
    XCTAssertEqual(GitCommand.switchBranch("feature/x"), ["switch", "--quiet", "feature/x"])
  }

  func testCreateBranchWithoutStartPoint() {
    XCTAssertEqual(GitCommand.createBranch("feature/y"), ["switch", "--quiet", "-c", "feature/y"])
  }

  func testCreateBranchWithStartPoint() {
    XCTAssertEqual(GitCommand.createBranch("feature/y", from: "origin/main"), ["switch", "--quiet", "-c", "feature/y", "origin/main"])
  }

  // MARK: - Fetch / pull

  func testFetchDefaultsToOrigin() {
    XCTAssertEqual(GitCommand.fetch(), ["fetch", "origin"])
  }

  func testFetchExplicitRemote() {
    XCTAssertEqual(GitCommand.fetch(remote: "upstream"), ["fetch", "upstream"])
  }

  /// ff-only is the deliberate default: a background pull that can't fast-forward surfaces as a
  /// git error instead of silently creating a merge commit the user didn't ask for.
  func testPullIsFastForwardOnly() {
    XCTAssertEqual(GitCommand.pull(), ["pull", "--ff-only", "--no-autostash"])
  }

  // MARK: - Log

  /// The record terminator is the literal 4-character git format text `%x00`, NOT an embedded
  /// `\u{0}` — a raw NUL inside a `Process` argument silently truncates the argument itself
  /// (arguments are C strings under the hood), so git would never even receive it.
  func testLogUsesUnitSeparatorFieldsAndNulRecordTerminator() {
    XCTAssertEqual(
      GitCommand.log(limit: 50),
      ["log", "--pretty=format:%H\u{1f}%an\u{1f}%aI\u{1f}%s%x00", "-n", "50"])
  }

  func testLogDefaultLimit() {
    XCTAssertEqual(GitCommand.log(), ["log", "--pretty=format:%H\u{1f}%an\u{1f}%aI\u{1f}%s%x00", "-n", "50"])
  }

  // MARK: - Stash

  func testStashPushWithoutMessage() {
    XCTAssertEqual(GitCommand.stashPush(), ["stash", "push"])
  }

  func testStashPushWithMessage() {
    XCTAssertEqual(GitCommand.stashPush(message: "wip"), ["stash", "push", "-m", "wip"])
  }

  func testStashList() {
    XCTAssertEqual(GitCommand.stashList(), ["stash", "list", "--pretty=format:%gd\u{1f}%s%x00"])
  }

  func testStashPopDefaultsToMostRecent() {
    XCTAssertEqual(GitCommand.stashPop(), ["stash", "pop", "--quiet"])
  }

  func testStashPopExplicitReference() {
    XCTAssertEqual(GitCommand.stashPop(reference: "stash@{1}"), ["stash", "pop", "--quiet", "stash@{1}"])
  }

  func testStashApplyDefaultsToMostRecent() {
    XCTAssertEqual(GitCommand.stashApply(), ["stash", "apply", "--quiet"])
  }

  func testStashApplyExplicitReference() {
    XCTAssertEqual(GitCommand.stashApply(reference: "stash@{1}"), ["stash", "apply", "--quiet", "stash@{1}"])
  }

  // MARK: - Discard

  func testDiscardChangesRestoresWorktreeForPaths() {
    XCTAssertEqual(GitCommand.discardChanges(["a.txt", "b.txt"]), ["restore", "--", ":(top,literal)a.txt", ":(top,literal)b.txt"])
  }
}
