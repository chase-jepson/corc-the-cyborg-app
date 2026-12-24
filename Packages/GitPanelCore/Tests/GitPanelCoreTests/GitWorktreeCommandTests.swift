import XCTest
@testable import GitPanelCore

/// Argument arrays for the worktree / ref-inspection builders the agent-per-worktree flow uses.
final class GitWorktreeCommandTests: XCTestCase {
  func testCreateBranchRefIsCreateOnly() {
    XCTAssertEqual(GitCommand.createBranchRef("cos/fix", at: "abc123"), ["update-ref", "refs/heads/cos/fix", "abc123", ""])
  }

  func testWorktreeAddChecksOutAnExistingBranchAfterDoubleDash() {
    XCTAssertEqual(
      GitCommand.worktreeAdd(path: "/private/tmp/repo.worktrees/fix", branch: "cos/fix"),
      ["worktree", "add", "--", "/private/tmp/repo.worktrees/fix", "cos/fix"])
  }

  func testWorktreeLockCarriesItsReasonBeforeDoubleDash() {
    XCTAssertEqual(
      GitCommand.worktreeLock(path: "/private/tmp/repo.worktrees/fix", reason: "CommandOS agent 1"),
      ["worktree", "lock", "--reason", "CommandOS agent 1", "--", "/private/tmp/repo.worktrees/fix"])
  }

  func testWorktreeUnlockTakesThePathAfterDoubleDash() {
    XCTAssertEqual(
      GitCommand.worktreeUnlock(path: "/private/tmp/repo.worktrees/fix"),
      ["worktree", "unlock", "--", "/private/tmp/repo.worktrees/fix"])
  }

  func testWorktreeListIsPorcelainNulDelimited() {
    XCTAssertEqual(GitCommand.worktreeList(), ["worktree", "list", "--porcelain", "-z"])
  }

  func testWorktreeRemoveHasNoForceFlag() {
    XCTAssertEqual(
      GitCommand.worktreeRemove(path: "/private/tmp/repo.worktrees/fix"),
      ["worktree", "remove", "--", "/private/tmp/repo.worktrees/fix"])
  }

  func testVerifyCommitPeelsToCommitQuietly() {
    XCTAssertEqual(
      GitCommand.verifyCommit("HEAD"),
      ["rev-parse", "--verify", "--quiet", "--end-of-options", "HEAD^{commit}"])
  }

  func testShowToplevel() {
    XCTAssertEqual(GitCommand.showToplevel(), ["rev-parse", "--show-toplevel"])
  }

  func testShowPrefix() {
    XCTAssertEqual(GitCommand.showPrefix(), ["rev-parse", "--show-prefix"])
  }

  func testGitCommonDirIsAbsolute() {
    XCTAssertEqual(GitCommand.gitCommonDir(), ["rev-parse", "--path-format=absolute", "--git-common-dir"])
  }

  func testCurrentBranchNameIsQuietSymbolicRef() {
    XCTAssertEqual(GitCommand.currentBranchName(), ["symbolic-ref", "--quiet", "--short", "HEAD"])
  }

  func testBranchExistsVerifiesFullLocalRef() {
    XCTAssertEqual(
      GitCommand.branchExists("cos"),
      ["rev-parse", "--verify", "--quiet", "--end-of-options", "refs/heads/cos"])
  }

  func testBranchRefsUnderPrefixListsFullRefNames() {
    XCTAssertEqual(
      GitCommand.branchRefs(under: "cos/"),
      ["for-each-ref", "--format=%(refname)", "refs/heads/cos/"])
  }

  func testCheckRefFormatValidatesAsBranch() {
    XCTAssertEqual(GitCommand.checkRefFormat(branch: "cos/fix"), ["check-ref-format", "--branch", "cos/fix"])
  }

  func testDeleteBranchIsCompareAndDeleteOnTheExpectedTip() {
    XCTAssertEqual(
      GitCommand.deleteBranch("cos/fix", ifAt: "abc123"),
      ["update-ref", "-d", "refs/heads/cos/fix", "abc123"])
  }

  func testIsAncestorEndsOptionsBeforeRevisions() {
    XCTAssertEqual(
      GitCommand.isAncestor("abc123", of: "refs/heads/main"),
      ["merge-base", "--is-ancestor", "--end-of-options", "abc123", "refs/heads/main"])
  }

  func testCommitCountCountsTheRangeFromBaseToTip() {
    XCTAssertEqual(
      GitCommand.commitCount(from: "refs/heads/main", to: "abc123"),
      ["rev-list", "--count", "--end-of-options", "refs/heads/main..abc123"])
  }

  func testGitDirIsAbsolute() {
    XCTAssertEqual(GitCommand.gitDir(), ["rev-parse", "--path-format=absolute", "--git-dir"])
  }

  func testVersion() {
    XCTAssertEqual(GitCommand.version(), ["--version"])
  }

  func testIgnoredAwareStatusListsIgnoredAndEveryUntrackedFile() {
    XCTAssertEqual(
      GitCommand.ignoredAwareStatus(),
      ["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain=v2", "-z", "--no-show-stash", "--ignored=matching", "--untracked-files=all"])
  }

  func testTrackedFilesWithTagsIsNulDelimited() {
    XCTAssertEqual(GitCommand.trackedFilesWithTags(), ["ls-files", "-v", "-z"])
  }

  func testTrackedFilesWithModesIsNulDelimited() {
    XCTAssertEqual(GitCommand.trackedFilesWithModes(), ["ls-files", "-s", "-z"])
  }

  func testHeadReflogPrintsFullShas() {
    XCTAssertEqual(GitCommand.headReflog(), ["reflog", "show", "--format=%H", "HEAD", "--"])
  }

  func testCommitsOnNoRefReadsRevisionsFromStdinBeforeNot() {
    XCTAssertEqual(
      GitCommand.commitsOnNoRef(limit: 5),
      ["rev-list", "--stdin", "--ignore-missing", "-n", "5", "--not", "--branches", "--tags", "--remotes"])
    XCTAssertEqual(
      GitCommand.commitsOnNoRef(limit: 5, ignoringBranch: "cos/fix"),
      ["rev-list", "--stdin", "--ignore-missing", "-n", "5", "--not", "--exclude=cos/fix", "--branches", "--tags",
       "--remotes"])
  }

  func testBranchReflogNamesTheFullRef() {
    XCTAssertEqual(GitCommand.branchReflog("cos/fix"), ["reflog", "show", "--format=%H", "refs/heads/cos/fix", "--"])
  }

  func testGitPathIsAbsolute() {
    XCTAssertEqual(GitCommand.gitPath("index"), ["rev-parse", "--path-format=absolute", "--git-path", "index"])
  }

  func testDeletedTrackedFilesIsNulDelimited() {
    XCTAssertEqual(GitCommand.deletedTrackedFiles(), ["ls-files", "--deleted", "-z"])
  }

  func testWorktreeOnlyRefs() {
    XCTAssertEqual(GitCommand.worktreeOnlyRefs(), ["for-each-ref", "--format=%(refname)", "refs/worktree/"])
  }

  func testIsBareRepository() {
    XCTAssertEqual(GitCommand.isBareRepository(), ["rev-parse", "--is-bare-repository"])
  }

  func testAbsoluteGitDir() {
    XCTAssertEqual(GitCommand.absoluteGitDir(), ["rev-parse", "--absolute-git-dir"])
  }

  func testShowSuperprojectWorkingTree() {
    XCTAssertEqual(GitCommand.showSuperprojectWorkingTree(), ["rev-parse", "--show-superproject-working-tree"])
  }

  func testPathExistsInCommitChecksTheTreeEntry() {
    XCTAssertEqual(GitCommand.pathExists("apps/web", inCommit: "abc123"), ["cat-file", "-e", "abc123:apps/web"])
  }

  /// Limits (L5): the scan reads this file's text only. It can't see arguments built elsewhere, and
  /// it doesn't catch a force expressed another way (e.g. a `-c` config or an environment variable).
  /// All git arguments must therefore stay in this file.
  ///
  /// Source scan, not a builder-by-builder check: a NEW builder added later that force-removes,
  /// force-creates, or force-deletes would slip past per-builder tests. Scans the file text itself,
  /// including short-flag clusters such as "-fd" or "-fB".
  func testGitCommandSourceNeverContainsForceOrResetFlags() throws {
    let source = try String(contentsOf: Self.gitCommandSourceURL, encoding: .utf8)
    XCTAssertEqual(Self.forbiddenFlags(in: source), [])
  }

  func testForbiddenFlagScanCatchesLongFormSinglesAndClusters() {
    XCTAssertEqual(Self.forbiddenFlags(in: #"["clean", "-fd"]"#), ["\"-fd\""])
    XCTAssertEqual(Self.forbiddenFlags(in: #"["branch", "-D", x]"#), ["\"-D\""])
    XCTAssertEqual(Self.forbiddenFlags(in: #"["switch", "-B"]"#), ["\"-B\""])
    XCTAssertEqual(Self.forbiddenFlags(in: #"["worktree", "remove", "--force"]"#), ["--force"])
    XCTAssertEqual(Self.forbiddenFlags(in: #"["commit", "-F", "-", "-b", "-d", "-e"]"#), [])
  }

  private static func forbiddenFlags(in source: String) -> [String] {
    var found = source.contains("--force") ? ["--force"] : []
    let shortFlag = /"-[A-Za-z]+"/
    for match in source.matches(of: shortFlag) where match.output.contains(where: { "fDB".contains($0) }) {
      found.append(String(match.output))
    }
    return found
  }

  private static var gitCommandSourceURL: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Sources/GitPanelCore/GitCommand.swift")
  }
}
