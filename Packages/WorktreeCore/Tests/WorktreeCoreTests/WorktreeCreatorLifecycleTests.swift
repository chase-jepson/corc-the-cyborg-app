import XCTest
import GitPanelCore
@testable import WorktreeCore

/// The create lifecycle around the lock (§3c R2/R3, §3b S1): the ownership hook runs before anything
/// is created, a queued create says so, cancellation never leaves a half-made copy, and a hung
/// `worktree add` is stopped. Fake runner, paths under a /private/tmp folder that never exists.
final class WorktreeCreatorLifecycleTests: XCTestCase {
  private static let sha = "1503a98c812d02e65daf37e8528e9f5050646efe"
  private let base = "/private/tmp/worktreelifecycle-\(UUID().uuidString)"
  private var repo: String { base + "/repo" }
  private var root: String { base + "/repo.worktrees" }
  private var path: String { root + "/fix-login" }
  private var mainOnlyList: String { "worktree \(repo)\0HEAD \(Self.sha)\0branch refs/heads/main\0\0" }
  private var addCommand: [String] { GitCommand.worktreeAdd(path: path, branch: "cos/fix-login") }
  private var createBranch: [String] { GitCommand.createBranchRef("cos/fix-login", at: Self.sha) }

  private func happyRunner() -> FakeGitRunner {
    FakeGitRunner(replies: [
      GitCommand.version(): .output("git version 2.55.0\n"),
      GitCommand.showToplevel(): .output(repo + "\n"),
      GitCommand.showPrefix(): .output("\n"),
      GitCommand.gitCommonDir(): .output(repo + "/.git\n"),
      GitCommand.verifyCommit("HEAD"): .output(Self.sha + "\n"),
      GitCommand.currentBranchName(): .output("main\n"),
      GitCommand.branchRefs(under: ""): .output("refs/heads/main\n"),
      GitCommand.worktreeList(): .output(mainOnlyList),
      GitCommand.checkRefFormat(branch: "cos/fix-login"): .output("cos/fix-login\n"),
      GitCommand.createBranchRef("cos/fix-login", at: Self.sha): .output(""),
      GitCommand.worktreeAdd(path: path, branch: "cos/fix-login"): .output(""),
    ])
  }

  /// Scripts the normal rollback of our worktree after `worktree add` succeeded.
  private func scriptRollback(_ runner: FakeGitRunner) {
    runner.setReplies(
      [
        .output(mainOnlyList),
        .output(mainOnlyList + "worktree \(path)\0HEAD \(Self.sha)\0branch refs/heads/cos/fix-login\0\0"),
      ],
      for: GitCommand.worktreeList())
    runner.setReply(.output(Self.sha + "\n"), for: GitCommand.verifyCommit("refs/heads/cos/fix-login"))
    runner.setReply(.output(""), for: GitCommand.ignoredAwareStatus())
    runner.setReply(.output(""), for: GitCommand.worktreeRemove(path: path))
    runner.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
  }

  private func request() -> WorktreeRequest {
    WorktreeRequest(
      projectFolder: URL(fileURLWithPath: repo), taskName: "Fix login", provider: "claude",
      date: Date(timeIntervalSince1970: 1_790_510_400), random: "ab12")
  }

  private static func cancelCurrentTask() {
    withUnsafeCurrentTask { $0?.cancel() }
  }

  // MARK: - Ownership hook (§3b S1: persist before create)

  func testBeforeCreatingSeesTheExactWorktreeBeforeAnythingIsCreated() async throws {
    let runner = happyRunner()
    let seen = LockedBox<(CreatedWorktree, Bool)?>(nil)
    let created = try await WorktreeCreator(runner: runner).create(request(), beforeCreating: { worktree in
      seen.set((worktree, runner.ranMutatingCommand))
    })
    XCTAssertEqual(seen.get()?.0, created)
    XCTAssertEqual(seen.get()?.1, false, "nothing may be created before the hook returns")
  }

  func testBeforeCreatingThatThrowsCreatesNothing() async {
    struct PersistFailed: Error {}
    let runner = happyRunner()
    do {
      _ = try await WorktreeCreator(runner: runner).create(request(), beforeCreating: { _ in throw PersistFailed() })
      XCTFail("expected the hook's error")
    } catch {
      XCTAssertTrue(error is PersistFailed)
    }
    XCTAssertFalse(runner.ranMutatingCommand)
  }

  // MARK: - Cancellation (§3c R2)

  func testCancelledBeforeTheBranchExistsCreatesNothing() async {
    let runner = happyRunner()
    do {
      _ = try await WorktreeCreator(runner: runner).create(request(), beforeCreating: { _ in Self.cancelCurrentTask() })
      XCTFail("expected CancellationError")
    } catch {
      XCTAssertTrue(error is CancellationError, "got \(error)")
    }
    XCTAssertFalse(runner.ranMutatingCommand)
  }

  func testCancelledAfterTheBranchExistsFinishesTheAddThenRollsBack() async {
    let fake = happyRunner()
    scriptRollback(fake)
    let runner = CancellingRunner(base: fake, after: createBranch)
    do {
      _ = try await WorktreeCreator(runner: runner).create(request())
      XCTFail("expected CancellationError")
    } catch {
      XCTAssertTrue(error is CancellationError, "got \(error)")
    }
    XCTAssertEqual(Array(fake.calls.suffix(7)), [
      createBranch,
      addCommand,
      GitCommand.worktreeList(),
      GitCommand.verifyCommit("refs/heads/cos/fix-login"),
      GitCommand.ignoredAwareStatus(),
      GitCommand.worktreeRemove(path: path),
      GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha),
    ])
  }

  func testCancelledCreateWhoseCopyCannotBeRolledBackSaysSo() async {
    let fake = happyRunner()
    scriptRollback(fake)
    fake.setReply(.output("?? notes.txt\0"), for: GitCommand.ignoredAwareStatus())
    let runner = CancellingRunner(base: fake, after: createBranch)
    do {
      _ = try await WorktreeCreator(runner: runner).create(request())
      XCTFail("expected rollbackFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: path))
    }
  }

  // MARK: - Empty "successful" git output (review M-B defense in depth)

  /// A `worktree list` that succeeded but printed nothing (lost output) must not read as "our copy
  /// isn't listed" — rollback refuses instead of deciding anything from it.
  func testRollbackRefusesAnEmptyWorktreeList() async {
    let runner = happyRunner()
    runner.setReply(.output(""), for: GitCommand.worktreeList())
    let copy = CreatedWorktree(
      path: path, branch: "cos/fix-login", baseCommit: Self.sha, baseBranch: "main", launchDirectory: path,
      repositoryToplevel: repo)
    do {
      try await WorktreeCreator(runner: runner).rollback(copy)
      XCTFail("expected rollbackFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: path))
    }
    XCTAssertFalse(runner.ranMutatingCommand)
  }

  func testCreateRefusesAnEmptyWorktreeList() async {
    let runner = happyRunner()
    runner.setReply(.output(""), for: GitCommand.worktreeList())
    do {
      _ = try await WorktreeCreator(runner: runner).create(request())
      XCTFail("expected gitFailed")
    } catch {
      guard case .gitFailed? = error as? WorktreeError else { return XCTFail("got \(error)") }
    }
    XCTAssertFalse(runner.ranMutatingCommand)
  }

  func testUnlockRefusesAnEmptyWorktreeListInsteadOfCallingTheCopyUnlisted() async {
    let runner = happyRunner()
    runner.setReply(.output(""), for: GitCommand.worktreeList())
    do {
      try await WorktreeLocker(runner: runner).unlock(path: path, repositoryToplevel: repo, agentID: UUID())
      XCTFail("expected unlockFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .unlockFailed(path: path))
    }
  }

  // MARK: - Queue and timeout (§3c R3)

  func testCreateQueuedBehindAnotherOnTheSameRepositorySaysItIsWaiting() async throws {
    let runner = happyRunner()
    let creator = WorktreeCreator(runner: runner)
    let (holding, holdingSignal) = AsyncStream<Void>.makeStream()
    let (release, releaseSignal) = AsyncStream<Void>.makeStream()
    let wasQueued = LockedBox(false)
    let request = request()

    let first = Task {
      try await creator.create(request, beforeCreating: { _ in
        holdingSignal.yield()
        for await _ in release { break }
      })
    }
    for await _ in holding { break }
    let second = Task {
      try await creator.create(request, onQueued: {
        wasQueued.set(true)
        releaseSignal.yield()
      })
    }
    _ = try await first.value
    _ = try await second.value
    XCTAssertTrue(wasQueued.get())
  }

  func testUnqueuedCreateNeverSaysItIsWaiting() async throws {
    let wasQueued = LockedBox(false)
    _ = try await WorktreeCreator(runner: happyRunner()).create(request(), onQueued: { wasQueued.set(true) })
    XCTAssertFalse(wasQueued.get())
  }

  func testHungAddIsStoppedAtTheTimeoutAndCleanedUp() async {
    let fake = happyRunner()
    fake.setReply(.output(""), for: GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
    let runner = HangingAddRunner(base: fake)
    let startedAt = Date()
    do {
      _ = try await WorktreeCreator(runner: runner, addTimeout: .milliseconds(200)).create(request())
      XCTFail("expected createFailed")
    } catch let error as WorktreeError {
      guard case let .createFailed(standardError, _) = error else { return XCTFail("got \(error)") }
      XCTAssertTrue(standardError.contains("didn't finish within"), standardError)
    } catch {
      XCTFail("got \(error)")
    }
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), 5)
    XCTAssertTrue(runner.wasCancelled.get(), "the hung git must be stopped, not abandoned")
    XCTAssertEqual(fake.calls.last, GitCommand.deleteBranch("cos/fix-login", ifAt: Self.sha))
  }
}

final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) {
    self.value = value
  }

  func get() -> Value { lock.withLock { value } }
  func set(_ newValue: Value) { lock.withLock { value = newValue } }
}

/// Delegates to a fake, cancelling the calling task right after `trigger` runs — a deterministic
/// "the user cancelled at this step".
private struct CancellingRunner: GitCommandRunning {
  let base: FakeGitRunner
  let after: [String]

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    let result = try await base.run(arguments, in: directory, standardInput: standardInput)
    if arguments == after { withUnsafeCurrentTask { $0?.cancel() } }
    return result
  }
}

/// `worktree add` never finishes until it is cancelled — a hung post-checkout hook.
private struct HangingAddRunner: GitCommandRunning {
  let base: FakeGitRunner
  let wasCancelled = LockedBox(false)

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    try await base.run(arguments, in: directory, standardInput: standardInput)
  }

  func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    guard arguments.starts(with: ["worktree", "add"]) else { return try await run(arguments, in: directory) }
    do {
      try await Task.sleep(for: .seconds(60))
    } catch {
      wasCancelled.set(true)
      throw error
    }
    return GitProcessResult(standardOutput: Data(), standardError: "", exitStatus: 0)
  }
}
