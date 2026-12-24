import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Fake-runner unit tests: exact command order, each preflight failure mapped to its error, and no
/// mutating command after a failed preflight. Paths sit under a /private/tmp folder that never
/// exists, so nothing touches the disk.
final class WorktreeCreatorTests: XCTestCase {
  private static let sha = "1503a98c812d02e65daf37e8528e9f5050646efe"
  private let base = "/private/tmp/worktreecreator-\(UUID().uuidString)"
  private var repo: String { base + "/repo" }
  private var root: String { base + "/repo.worktrees" }

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  private func happyRunner(prefix: String = "") -> FakeGitRunner {
    FakeGitRunner(replies: [
      GitCommand.version(): .output("git version 2.55.0\n"),
      GitCommand.showToplevel(): .output(repo + "\n"),
      GitCommand.showPrefix(): .output(prefix + "\n"),
      GitCommand.gitCommonDir(): .output(repo + "/.git\n"),
      GitCommand.verifyCommit("HEAD"): .output(Self.sha + "\n"),
      GitCommand.currentBranchName(): .output("main\n"),
      GitCommand.branchRefs(under: ""): .output("refs/heads/main\n"),
      GitCommand.worktreeList(): .output("worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"),
      GitCommand.checkRefFormat(branch: "cos/fix-login"): .output("cos/fix-login\n"),
      GitCommand.createBranchRef("cos/fix-login", at: Self.sha): .output(""),
      GitCommand.worktreeAdd(path: root + "/fix-login", branch: "cos/fix-login"): .output(""),
    ])
  }

  private func request(task: String? = "Fix login") -> WorktreeRequest {
    WorktreeRequest(
      projectFolder: URL(fileURLWithPath: repo), taskName: task, provider: "claude",
      date: Date(timeIntervalSince1970: 1_790_510_400), random: "ab12")
  }

  private func creator(_ runner: FakeGitRunner) -> WorktreeCreator {
    WorktreeCreator(runner: runner, calendar: Self.utc)
  }

  private func assertCreateFails(
    _ runner: FakeGitRunner, with expected: WorktreeError, file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      _ = try await creator(runner).create(request())
      XCTFail("expected \(expected)", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? WorktreeError, expected, file: file, line: line)
    }
    XCTAssertFalse(runner.ranMutatingCommand, "no mutating command after a failed preflight", file: file, line: line)
  }

  // MARK: - Happy path

  func testCreateRunsPreflightThenAddInExactOrder() async throws {
    let runner = happyRunner()
    let created = try await creator(runner).create(request())

    XCTAssertEqual(runner.calls, [
      GitCommand.version(),
      GitCommand.showToplevel(),
      GitCommand.showPrefix(),
      GitCommand.gitCommonDir(),
      GitCommand.verifyCommit("HEAD"),
      GitCommand.currentBranchName(),
      GitCommand.branchRefs(under: ""),
      GitCommand.worktreeList(),
      GitCommand.checkRefFormat(branch: "cos/fix-login"),
      GitCommand.createBranchRef("cos/fix-login", at: Self.sha),
      GitCommand.worktreeAdd(path: root + "/fix-login", branch: "cos/fix-login"),
    ])
    XCTAssertTrue(runner.directories.allSatisfy { $0.path == repo })
    XCTAssertEqual(created, CreatedWorktree(
      path: root + "/fix-login", branch: "cos/fix-login", baseCommit: Self.sha, baseBranch: "main",
      launchDirectory: root + "/fix-login", repositoryToplevel: repo))
  }

  func testSubfolderProjectLaunchesInTheSameSubfolderOfTheWorktree() async throws {
    let runner = happyRunner(prefix: "apps/web/")
    runner.setReply(.output(""), for: GitCommand.pathExists("apps/web", inCommit: Self.sha))
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.launchDirectory, root + "/fix-login/apps/web")
  }

  /// git reports real paths today, so this feeds the /tmp symlink form on purpose: the stored path,
  /// the path handed to `worktree add`, and the rollback directory must all be the /private form.
  func testNonCanonicalCommonDirStillYieldsCanonicalPaths() async throws {
    let tmpForm = base.replacingOccurrences(of: "/private/tmp", with: "/tmp")
    let runner = happyRunner()
    runner.setReply(.output(tmpForm + "/repo/.git\n"), for: GitCommand.gitCommonDir())
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.path, root + "/fix-login")
    XCTAssertEqual(created.repositoryToplevel, repo)
    XCTAssertEqual(runner.calls.last, GitCommand.worktreeAdd(path: root + "/fix-login", branch: "cos/fix-login"))
  }

  func testDetachedHeadHasNoBaseBranch() async throws {
    let runner = happyRunner()
    runner.setReply(.failure(""), for: GitCommand.currentBranchName())
    let created = try await creator(runner).create(request())
    XCTAssertNil(created.baseBranch)
  }

  func testNoTaskNameUsesGeneratedName() async throws {
    let runner = happyRunner()
    runner.setReply(.output("cos/claude-0927-ab12\n"), for: GitCommand.checkRefFormat(branch: "cos/claude-0927-ab12"))
    runner.setReply(
      .output(""),
      for: GitCommand.worktreeAdd(path: root + "/claude-0927-ab12", branch: "cos/claude-0927-ab12"))
    runner.setReply(.output(""), for: GitCommand.createBranchRef("cos/claude-0927-ab12", at: Self.sha))
    let created = try await creator(runner).create(request(task: nil))
    XCTAssertEqual(created.branch, "cos/claude-0927-ab12")
  }

  // MARK: - Name clashes

  func testExistingBranchMovesToNextSuffixCaseInsensitively() async throws {
    let runner = happyRunner()
    runner.setReply(.output("refs/heads/cos/Fix-Login\n"), for: GitCommand.branchRefs(under: ""))
    runner.setReply(.output(""), for: GitCommand.checkRefFormat(branch: "cos/fix-login-2"))
    runner.setReply(
      .output(""), for: GitCommand.worktreeAdd(path: root + "/fix-login-2", branch: "cos/fix-login-2"))
    runner.setReply(.output(""), for: GitCommand.createBranchRef("cos/fix-login-2", at: Self.sha))
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.branch, "cos/fix-login-2")
  }

  /// §3c R4: `COS/Fix-Login` lives in the same ref folder as `cos/fix-login` on a case-insensitive
  /// disk, so a case-sensitive `refs/heads/cos/` listing would miss it.
  func testBranchUnderUppercasePrefixCountsAsTaken() async throws {
    let runner = happyRunner()
    runner.setReply(.output("refs/heads/COS/Fix-Login\nrefs/heads/main\n"), for: GitCommand.branchRefs(under: ""))
    runner.setReply(.output(""), for: GitCommand.checkRefFormat(branch: "cos/fix-login-2"))
    runner.setReply(
      .output(""), for: GitCommand.worktreeAdd(path: root + "/fix-login-2", branch: "cos/fix-login-2"))
    runner.setReply(.output(""), for: GitCommand.createBranchRef("cos/fix-login-2", at: Self.sha))
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.branch, "cos/fix-login-2")
  }

  func testBranchNestedUnderTheLeafAlsoCountsAsTaken() async throws {
    let runner = happyRunner()
    runner.setReply(.output("refs/heads/cos/fix-login/older\n"), for: GitCommand.branchRefs(under: ""))
    runner.setReply(.output(""), for: GitCommand.checkRefFormat(branch: "cos/fix-login-2"))
    runner.setReply(
      .output(""), for: GitCommand.worktreeAdd(path: root + "/fix-login-2", branch: "cos/fix-login-2"))
    runner.setReply(.output(""), for: GitCommand.createBranchRef("cos/fix-login-2", at: Self.sha))
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.branch, "cos/fix-login-2")
  }

  func testRegisteredButMissingWorktreeFolderCountsAsTaken() async throws {
    let runner = happyRunner()
    runner.setReply(
      .output("worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
        + "worktree \(root)/fix-login\0HEAD \(Self.sha)\0detached\0prunable gitdir file points to non-existent location\0\0"),
      for: GitCommand.worktreeList())
    runner.setReply(.output(""), for: GitCommand.checkRefFormat(branch: "cos/fix-login-2"))
    runner.setReply(
      .output(""), for: GitCommand.worktreeAdd(path: root + "/fix-login-2", branch: "cos/fix-login-2"))
    runner.setReply(.output(""), for: GitCommand.createBranchRef("cos/fix-login-2", at: Self.sha))
    let created = try await creator(runner).create(request())
    XCTAssertEqual(created.branch, "cos/fix-login-2")
  }

  // MARK: - Preflight failures

  func testOldGitIsRefusedBeforeAnythingElse() async {
    let runner = happyRunner()
    runner.setReply(.output("git version 2.35.1\n"), for: GitCommand.version())
    await assertCreateFails(runner, with: .gitTooOld(version: "2.35.1"))
    XCTAssertEqual(runner.calls, [GitCommand.version()])
  }

  func testUnreadableGitVersionIsNotCalledTooOld() async {
    let runner = happyRunner()
    runner.setReply(.output("something unexpected\n"), for: GitCommand.version())
    await assertCreateFails(runner, with: .gitVersionUnreadable)
  }

  func testAppleGitVersionStringParses() async throws {
    let runner = happyRunner()
    runner.setReply(.output("git version 2.39.5 (Apple Git-154)\n"), for: GitCommand.version())
    _ = try await creator(runner).create(request())
  }

  func testNonRepositoryIsRefused() async {
    let runner = happyRunner()
    runner.setReply(.failure("fatal: not a git repository"), for: GitCommand.showToplevel())
    runner.setReply(.failure("fatal: not a git repository"), for: GitCommand.isBareRepository())
    await assertCreateFails(runner, with: .notAGitRepository)
  }

  func testBareRepositoryIsNamedAsBare() async {
    let runner = happyRunner()
    runner.setReply(.failure("fatal: this operation must be run in a work tree"), for: GitCommand.showToplevel())
    runner.setReply(.output("true\n"), for: GitCommand.isBareRepository())
    await assertCreateFails(runner, with: .unsupportedRepository(.bareRepository))
  }

  func testNonStandardCommonDirectoryIsRefused() async {
    let runner = happyRunner()
    runner.setReply(.output(base + "/repo.git\n"), for: GitCommand.gitCommonDir())
    await assertCreateFails(runner, with: .unsupportedRepository(.gitDataElsewhere))
  }

  func testEmptyRepositoryIsRefused() async {
    let runner = happyRunner()
    runner.setReply(.failure(""), for: GitCommand.verifyCommit("HEAD"))
    await assertCreateFails(runner, with: .noCommitsYet)
  }

  func testUncommittedProjectSubfolderIsRefused() async {
    let runner = happyRunner(prefix: "scratch/")
    runner.setReply(.failure("fatal: path 'scratch' does not exist in 'HEAD'"), for: GitCommand.pathExists("scratch", inCommit: Self.sha))
    await assertCreateFails(runner, with: .projectFolderNotCommitted)
  }

  func testBranchNamedCosBlocksThePrefix() async {
    let runner = happyRunner()
    runner.setReply(.output("refs/heads/cos\nrefs/heads/main\n"), for: GitCommand.branchRefs(under: ""))
    await assertCreateFails(runner, with: .branchPrefixBlocked(existingBranch: "cos"))
  }

  /// §3c R4: on a case-insensitive disk a branch `COS` is the same ref file as `cos`.
  func testBranchNamedCosInAnyCaseBlocksThePrefix() async {
    let runner = happyRunner()
    runner.setReply(.output("refs/heads/COS\nrefs/heads/main\n"), for: GitCommand.branchRefs(under: ""))
    await assertCreateFails(runner, with: .branchPrefixBlocked(existingBranch: "COS"))
  }

  func testRejectedRefFormatIsRefused() async {
    let runner = happyRunner()
    runner.setReply(.failure("fatal: 'cos/fix-login' is not a valid branch name"), for: GitCommand.checkRefFormat(branch: "cos/fix-login"))
    await assertCreateFails(runner, with: .branchNameInvalid(name: "cos/fix-login"))
  }

  func testWorktreeRootInsideAnotherWorktreeIsRefused() async {
    let runner = happyRunner()
    runner.setReply(
      .output("worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0worktree \(base)\0HEAD \(Self.sha)\0detached\0\0"),
      for: GitCommand.worktreeList())
    await assertCreateFails(runner, with: .worktreeRootInsideRepository(path: root))
  }

  // MARK: - Failed branch creation or worktree add

  private var addCommand: [String] {
    GitCommand.worktreeAdd(path: root + "/fix-login", branch: "cos/fix-login")
  }

  private var mainOnlyList: String {
    "worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
  }

  private func failedAddRunner(stderr: String) -> FakeGitRunner {
    let runner = happyRunner()
    runner.setReply(.failure(stderr), for: addCommand)
    return runner
  }

  private func createError(_ runner: FakeGitRunner) async -> WorktreeError? {
    do {
      _ = try await creator(runner).create(request())
      XCTFail("expected create to fail")
      return nil
    } catch {
      return error as? WorktreeError
    }
  }

  /// Create-only branch creation lost a race: nothing of ours exists, so nothing is touched.
  func testBranchCreationRefusedTouchesNothing() async {
    let runner = happyRunner()
    runner.setReply(
      .failure("fatal: cannot lock ref 'refs/heads/cos/fix-login': reference already exists"),
      for: GitCommand.createBranchRef("cos/fix-login", at: Self.sha))

    let error = await createError(runner)

    XCTAssertEqual(error, .createFailed(
      standardError: "fatal: cannot lock ref 'refs/heads/cos/fix-login': reference already exists", hookFailed: false))
    XCTAssertEqual(runner.calls.last, GitCommand.createBranchRef("cos/fix-login", at: Self.sha), "nothing runs after the refusal")
  }

  /// A failing post-checkout hook: git exits non-zero AFTER checking our branch out at our path.
  func testFailedAddThatLeftOurWorktreeRollsItBackThroughTheNormalRollback() async {
    let stderr = "Preparing worktree (checking out 'cos/fix-login')\nHEAD is now at 1503a98 base\nboom\n"
    let runner = failedAddRunner(stderr: stderr)
    runner.setReplies(
      [
        .output(mainOnlyList),
        .output(mainOnlyList + "worktree \(root)/fix-login\0HEAD \(Self.sha)\0branch refs/heads/cos/fix-login\0\0"),
      ],
      for: GitCommand.worktreeList())
    runner.setReply(.output(Self.sha + "\n"), for: GitCommand.verifyCommit("refs/heads/cos/fix-login"))
    runner.setReply(.output(""), for: GitCommand.ignoredAwareStatus())
    runner.setReply(.output(""), for: GitCommand.worktreeRemove(path: root + "/fix-login"))
    runner.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))

    let error = await createError(runner)

    XCTAssertEqual(error, .createFailed(standardError: stderr, hookFailed: true))
    XCTAssertEqual(Array(runner.calls.suffix(7)), [
      addCommand,
      GitCommand.worktreeList(),
      GitCommand.worktreeList(),
      GitCommand.verifyCommit("refs/heads/cos/fix-login"),
      GitCommand.ignoredAwareStatus(),
      GitCommand.worktreeRemove(path: root + "/fix-login"),
      GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha),
    ])
    XCTAssertTrue(error?.message.hasPrefix("Couldn't finish creating the copy: a git hook failed.") ?? false)
    XCTAssertFalse(error?.message.contains("Preparing worktree") ?? true)
    XCTAssertTrue(error?.message.contains("boom") ?? false)
  }

  /// Hook wording comes from what git left on disk, never from matching text like "webhook".
  func testFailureMentioningWebhookIsNotCalledAHookFailure() async {
    let runner = failedAddRunner(stderr: "fatal: could not create work tree dir 'fix-webhook'\n")
    runner.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
    let error = await createError(runner)
    XCTAssertEqual(error, .createFailed(standardError: "fatal: could not create work tree dir 'fix-webhook'\n", hookFailed: false))
    XCTAssertFalse(error?.message.contains("hook failed") ?? true)
  }

  func testFailedAddBeforeCheckoutCompareAndDeletesOurBranch() async {
    let runner = failedAddRunner(stderr: "fatal: could not create leading directories\n")
    runner.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))

    let error = await createError(runner)

    XCTAssertEqual(error, .createFailed(standardError: "fatal: could not create leading directories\n", hookFailed: false))
    XCTAssertEqual(runner.calls.last, GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
  }

  func testOurBranchThatMovedIsReportedAsTheOnlyLeftover() async {
    let runner = failedAddRunner(stderr: "fatal: boom\n")
    runner.setReply(.failure("fatal: cannot lock ref"), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))

    let error = await createError(runner)

    XCTAssertEqual(error, .createLeftovers(path: nil, branch: "cos/fix-login", standardError: "fatal: boom\n"))
    XCTAssertTrue(error?.message.contains("cos/fix-login") ?? false)
    XCTAssertFalse(error?.message.contains(root) ?? true)
  }

  func testOurBranchCheckedOutElsewhereIsKept() async {
    let runner = failedAddRunner(stderr: "fatal: boom\n")
    runner.setReplies(
      [
        .output(mainOnlyList),
        .output(mainOnlyList + "worktree \(base)/elsewhere\0HEAD \(Self.sha)\0branch refs/heads/cos/fix-login\0\0"),
      ],
      for: GitCommand.worktreeList())

    let error = await createError(runner)

    XCTAssertEqual(error, .createLeftovers(path: nil, branch: "cos/fix-login", standardError: "fatal: boom\n"))
    XCTAssertFalse(runner.calls.contains { $0.first == "update-ref" && $0.contains("-d") })
  }

  /// Someone else's worktree (another branch) took our path after preflight. Theirs is untouched;
  /// only our own branch is compare-and-deleted.
  func testSomeoneElsesWorktreeAtOurPathIsLeftAlone() async {
    let runner = failedAddRunner(stderr: "fatal: '\(root)/fix-login' already exists\n")
    runner.setReplies(
      [
        .output(mainOnlyList),
        .output(mainOnlyList + "worktree \(root)/fix-login\0HEAD \(Self.sha)\0branch refs/heads/theirs\0\0"),
      ],
      for: GitCommand.worktreeList())
    runner.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))

    let error = await createError(runner)

    XCTAssertEqual(error, .createBlockedByExistingFolder(
      path: root + "/fix-login", leftoverBranch: nil, standardError: "fatal: '\(root)/fix-login' already exists\n"))
    XCTAssertFalse(runner.calls.contains { $0.starts(with: ["worktree", "remove"]) })
    XCTAssertEqual(runner.calls.last, GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
  }

  func testOurWorktreeThatCannotBeRolledBackIsReportedWithItsPath() async {
    let runner = failedAddRunner(stderr: "boom\n")
    runner.setReplies(
      [
        .output(mainOnlyList),
        .output(mainOnlyList + "worktree \(root)/fix-login\0HEAD \(Self.sha)\0branch refs/heads/cos/fix-login\0\0"),
      ],
      for: GitCommand.worktreeList())
    runner.setReply(.output(Self.sha + "\n"), for: GitCommand.verifyCommit("refs/heads/cos/fix-login"))
    runner.setReply(.output("! secret.env\0"), for: GitCommand.ignoredAwareStatus())

    let error = await createError(runner)

    XCTAssertEqual(error, .createLeftovers(path: root + "/fix-login", branch: "cos/fix-login", standardError: "boom\n"))
    XCTAssertFalse(runner.calls.contains { $0.starts(with: ["worktree", "remove"]) || $0 == GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha) })
  }

  // MARK: - Rollback

  private func created() -> CreatedWorktree {
    CreatedWorktree(
      path: root + "/fix-login", branch: "cos/fix-login", baseCommit: Self.sha, baseBranch: "main",
      launchDirectory: root + "/fix-login", repositoryToplevel: repo)
  }

  private func rollbackRunner(worktreeHead: String = WorktreeCreatorTests.sha, branchTip: String = WorktreeCreatorTests.sha) -> FakeGitRunner {
    FakeGitRunner(replies: [
      GitCommand.worktreeList(): .output(
        "worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"
          + "worktree \(root)/fix-login\0HEAD \(worktreeHead)\0branch refs/heads/cos/fix-login\0\0"),
      GitCommand.verifyCommit("refs/heads/cos/fix-login"): .output(branchTip + "\n"),
      GitCommand.ignoredAwareStatus(): .output(""),
      GitCommand.worktreeRemove(path: root + "/fix-login"): .output(""),
      GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha): .output(""),
    ])
  }

  func testRollbackChecksForLeftoverFilesThenRemovesThenCompareAndDeletes() async throws {
    let runner = rollbackRunner()
    try await creator(runner).rollback(created())
    XCTAssertEqual(runner.calls, [
      GitCommand.worktreeList(),
      GitCommand.verifyCommit("refs/heads/cos/fix-login"),
      GitCommand.ignoredAwareStatus(),
      GitCommand.worktreeRemove(path: root + "/fix-login"),
      GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha),
    ])
    XCTAssertEqual(runner.directories.map(\.path), [repo, repo, root + "/fix-login", repo, repo])
  }

  /// Porcelain `#` header lines (e.g. `# stash 1` under `status.showStash=true`) are not files, so
  /// rollback proceeds.
  func testRollbackIgnoresPorcelainHeaderLines() async throws {
    let runner = rollbackRunner()
    runner.setReply(.output("# stash 1\0"), for: GitCommand.ignoredAwareStatus())
    try await creator(runner).rollback(created())
    XCTAssertEqual(runner.calls.last, GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
  }

  func testRollbackTouchesNothingWhenIgnoredOrUntrackedFilesExist() async {
    let runner = rollbackRunner()
    runner.setReply(.output("! secret.env\0"), for: GitCommand.ignoredAwareStatus())
    await assertRollbackRefusedWithoutMutation(runner)
  }

  func testRollbackTouchesNothingWhenBranchMoved() async {
    let runner = rollbackRunner(branchTip: "ffffffffffffffffffffffffffffffffffffffff")
    await assertRollbackRefusedWithoutMutation(runner)
  }

  func testRollbackTouchesNothingWhenWorktreeHeadMoved() async {
    let runner = rollbackRunner(worktreeHead: "ffffffffffffffffffffffffffffffffffffffff")
    await assertRollbackRefusedWithoutMutation(runner)
  }

  func testRollbackTouchesNothingWhenWorktreeIsNotListed() async {
    let runner = rollbackRunner()
    runner.setReply(.output("worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0"), for: GitCommand.worktreeList())
    await assertRollbackRefusedWithoutMutation(runner)
  }

  func testRollbackReportsFailureWhenGitRefusesRemove() async {
    let runner = rollbackRunner()
    runner.setReply(.failure("fatal: contains modified or untracked files"), for: GitCommand.worktreeRemove(path: root + "/fix-login"))
    do {
      try await creator(runner).rollback(created())
      XCTFail("expected rollbackFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: root + "/fix-login"))
    }
    XCTAssertFalse(runner.calls.contains { $0.first == "update-ref" }, "branch must survive when the folder did")
  }

  private func assertRollbackRefusedWithoutMutation(
    _ runner: FakeGitRunner, file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      try await creator(runner).rollback(created())
      XCTFail("expected rollbackFailed", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: root + "/fix-login"), file: file, line: line)
    }
    XCTAssertFalse(runner.ranMutatingCommand, file: file, line: line)
  }

  // MARK: - Messages

  func testEveryErrorHasAPlainMessage() {
    let errors: [WorktreeError] = [
      .notAGitRepository, .unsupportedRepository(.bareRepository), .unsupportedRepository(.submodule), .noCommitsYet,
      .gitVersionUnreadable,
      .gitTooOld(version: "2.30.0"), .projectFolderNotCommitted,
      .folderAlreadyExists(path: "/private/tmp/x"), .worktreeRootInsideRepository(path: "/private/tmp/x"),
      .branchPrefixBlocked(existingBranch: "cos"), .branchNameInvalid(name: "cos/x"),
      .gitFailed(standardError: ""), .createFailed(standardError: "", hookFailed: false),
      .createFailed(standardError: "", hookFailed: true),
      .createLeftovers(path: "/private/tmp/x", branch: "cos/x", standardError: ""),
      .createLeftovers(path: nil, branch: "cos/x", standardError: ""),
      .createBlockedByExistingFolder(path: "/private/tmp/x", leftoverBranch: nil, standardError: ""),
      .createBlockedByExistingFolder(path: "/private/tmp/x", leftoverBranch: "cos/x", standardError: ""),
      .rollbackFailed(path: "/private/tmp/x"),
      .lockFailed(path: "/private/tmp/x", standardError: ""), .unlockFailed(path: "/private/tmp/x"),
      .alreadyLocked(path: "/private/tmp/x", reason: nil), .alreadyLocked(path: "/private/tmp/x", reason: "r"),
    ]
    for error in errors {
      XCTAssertFalse(error.message.isEmpty)
      XCTAssertFalse(error.message.contains("Worktrees list"), "no UI exists for that yet")
    }
    XCTAssertTrue(WorktreeError.gitTooOld(version: "2.30.0").message.contains("2.36"))
    let quoted = #"'/private/tmp/it'\''s here'"#
    for error in [
      WorktreeError.alreadyLocked(path: "/private/tmp/it's here", reason: nil),
      .unlockFailed(path: "/private/tmp/it's here"),
    ] {
      let lines = error.message.split(separator: "\n").map(String.init)
      XCTAssertTrue(lines.contains("git -C \(quoted) worktree unlock \(quoted)"), error.message)
    }
    XCTAssertEqual(
      WorktreeError.unsupportedRepository(.bareRepository).message,
      "This is a bare Git repository, with no checked-out files. Corc can't make copies of it.")
    XCTAssertEqual(
      WorktreeError.unsupportedRepository(.usesBareRepository).message,
      "This folder uses a bare Git repository, and is not a checkout of it. Corc can't make copies of it.")
    XCTAssertEqual(
      WorktreeError.unsupportedRepository(.submodule).message,
      "This folder is a Git submodule. Corc can't make copies of it.")
    XCTAssertEqual(
      WorktreeError.unsupportedRepository(.checkoutOfBareRepository).message,
      "This folder is a checkout of a bare Git repository. Corc can't make copies of it.")
    XCTAssertEqual(
      WorktreeError.unsupportedRepository(.gitDataElsewhere).message,
      "This repository keeps its Git data in another folder. Corc can't make copies of it.")
    let blocked = WorktreeError.createBlockedByExistingFolder(path: "/private/tmp/x", leftoverBranch: nil, standardError: "").message
    XCTAssertTrue(blocked.contains("left that folder alone"))
    XCTAssertFalse(blocked.contains("may still exist"), "never call a folder we didn't make a leftover")
    XCTAssertEqual(WorktreeError.projectFolderNotCommitted.message, "This folder isn't committed in git yet, so a copy wouldn't include it.")
  }
}
