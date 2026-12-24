import XCTest
import CommandOSShell
import GitPanelCore
@testable import WorktreeCore

/// §3c R1 against real git: a copy locked for a running agent can't be rolled back, a lock is only
/// ever released by the agent that took it, and a retry by the same agent is harmless.
final class WorktreeLockerIntegrationTests: XCTestCase {
  private var container: URL!
  private let agent = UUID()
  private let otherAgent = UUID()

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("worktreelocker-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container)
  }

  private static let handOverTimeout: Duration = .seconds(5)

  private var environment: ProcessLaunchEnvironment {
    ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment)
  }

  /// A fresh repository with one CommandOS copy in it.
  private func makeCopy() async throws -> CreatedWorktree {
    let repo = container.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try shell("git init -q -b main && git -c user.email=t@example.com -c user.name=T commit -q --allow-empty -m base", in: repo)
    return try await WorktreeCreator(launchEnvironment: environment).create(
      WorktreeRequest(projectFolder: repo, taskName: "Lock test", provider: "claude", date: Date(), random: "ab12"))
  }

  private func lockReason(of copy: CreatedWorktree) throws -> String {
    try shell("git worktree list --porcelain | grep '^locked' || true", in: URL(fileURLWithPath: copy.repositoryToplevel))
  }

  /// Test scaffolding only; strips GIT_* like the runner does.
  @discardableResult
  private func shell(_ command: String, in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw NSError(domain: "shell", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: command])
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testLockedCopyCannotBeRolledBackUntilItsAgentUnlocksIt() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    let creator = WorktreeCreator(launchEnvironment: environment)

    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: agent))
    do {
      try await creator.rollback(copy)
      XCTFail("rollback must refuse a locked copy")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: copy.path))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))

    try await locker.unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    XCTAssertEqual(try lockReason(of: copy), "")
    try await creator.rollback(copy)
    XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
  }

  func testLockingAgainForTheSameAgentIsHarmless() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: agent))
  }

  func testCopyLockedForAnotherAgentIsRefused() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: otherAgent)
    do {
      try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
      XCTFail("expected lockFailed")
    } catch let error as WorktreeError {
      XCTAssertEqual(error, .alreadyLocked(path: copy.path, reason: WorktreeLocker.reason(agentID: otherAgent)))
      // Review L2/M-A: a stale lock (a crash, a failed save) comes with the exact way out, on a line
      // of its own that works pasted into a new Terminal (any folder).
      let command = "git -C '\(copy.path)' worktree unlock '\(copy.path)'"
      let lines = error.message.split(separator: "\n").map(String.init)
      XCTAssertTrue(lines.contains(command), error.message)
      try shell(command, in: URL(fileURLWithPath: "/"))
      XCTAssertEqual(try lockReason(of: copy), "", "the printed command must release the lock")
    }
  }

  /// Never release a lock some other agent (or the user) took.
  func testUnlockLeavesAnotherAgentsLockInPlace() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: otherAgent)
    try await locker.unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: otherAgent))
  }

  func testUnlockingAnUnlockedCopyIsHarmless() async throws {
    let copy = try await makeCopy()
    try await WorktreeLocker(launchEnvironment: environment)
      .unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agent)
    XCTAssertEqual(try lockReason(of: copy), "")
  }

  /// ⟲ core-three I1c #4: the Own-copy lock follows the agent to its next generation. The successor
  /// holds it from the hand-over on, and the predecessor's exit unlock (it runs once that process is
  /// gone) leaves the successor's lock in place.
  func testAHandOverMovesTheLockToTheSuccessorAndThePredecessorsExitKeepsIt() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    let (predecessor, successor) = (agent, otherAgent)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)

    try await locker.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)
    let afterHandOver = try lockReason(of: copy)
    try await locker.unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)

    XCTAssertEqual(afterHandOver, "locked " + WorktreeLocker.reason(agentID: successor))
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: successor))
  }

  /// ⟲ A copy someone else locked is never taken by a hand-over: their lock stays, and it says why.
  func testAHandOverNeverTakesALockSomeoneElseHolds() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    let stranger = UUID()
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: stranger)

    do {
      try await locker.handOver(path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: agent, to: otherAgent)
      XCTFail("expected alreadyLocked")
    } catch let error as WorktreeError {
      XCTAssertEqual(error, .alreadyLocked(path: copy.path, reason: WorktreeLocker.reason(agentID: stranger)))
    }
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: stranger))
  }

  /// ⟲ review-i1c N-A: git hangs on the successor's lock. The hand-over's try times out (and is
  /// cancelled); the lock for the successor is tried once more with a fresh bound, outside that try, and
  /// the copy ends up locked for the successor — never left unlocked. The timeout bounds the real-git list
  /// and unlock before the hung lock too (they took 0.5–0.7 s at load 18, the same as the remover's checks),
  /// so it leaves them room; the hung lock alone then waits the whole of it.
  func testAHungHandOverRetriesTheSuccessorsLockOutsideTheTimeout() async throws {
    let copy = try await makeCopy()
    let (predecessor, successor) = (agent, otherAgent)
    try await WorktreeLocker(launchEnvironment: environment)
      .lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)
    let hangingRunner = HangOnceRunner(
      base: GitCommandRunner(launchEnvironment: environment),
      hangs: GitCommand.worktreeLock(path: copy.path, reason: WorktreeLocker.reason(agentID: successor)))
    let hanging = WorktreeLocker(runner: hangingRunner, timeout: Self.handOverTimeout)

    let result = try await hanging.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)

    XCTAssertTrue(
      hangingRunner.hasHung,
      "the checks and the unlock before the hung lock outlasted the \(Self.handOverTimeout.spokenSeconds) timeout: too loaded to test")
    XCTAssertEqual(result, .lockedForNext)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: successor))
  }

  /// ⟲ review-i1c N-A, the predecessor's exit after a hand-over that worked: its exit moves the lock to
  /// the live successor again (the same hand-over), which keeps the successor's lock.
  func testAPredecessorsExitAfterAHandOverKeepsTheSuccessorsLock() async throws {
    let copy = try await makeCopy()
    let locker = WorktreeLocker(launchEnvironment: environment)
    let (predecessor, successor) = (agent, otherAgent)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)
    try await locker.handOver(path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)

    let atExit = try await locker.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)

    XCTAssertEqual(atExit, .lockedForNext)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: successor))
  }

  /// ⟲ review-i1c N-A, a hand-over whose successor lock fails twice: it says the copy is unlocked, and
  /// the predecessor's exit then locks it for the live successor.
  func testAFailedHandOverSaysTheCopyIsUnlockedAndThePredecessorsExitLocksItForTheSuccessor() async throws {
    let copy = try await makeCopy()
    let (predecessor, successor) = (agent, otherAgent)
    let locker = WorktreeLocker(launchEnvironment: environment)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)
    let failing = WorktreeLocker(
      runner: FailingRunner(
        base: GitCommandRunner(launchEnvironment: environment),
        fails: GitCommand.worktreeLock(path: copy.path, reason: WorktreeLocker.reason(agentID: successor))))

    let result = try await failing.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)
    let afterFailure = try lockReason(of: copy)
    let atExit = try await locker.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)

    XCTAssertEqual(result, .unlocked)
    XCTAssertEqual(afterFailure, "")
    XCTAssertEqual(atExit, .lockedForNext)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: successor))
  }

  /// ⟲ review-i1c N-A, a hand-over whose unlock fails: it says the copy is still the predecessor's, and
  /// the predecessor's exit then moves the lock to the live successor.
  func testAHandOverWhoseUnlockFailsSaysThePredecessorKeepsItUntilItsExit() async throws {
    let copy = try await makeCopy()
    let (predecessor, successor) = (agent, otherAgent)
    let locker = WorktreeLocker(launchEnvironment: environment)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: predecessor)
    let failing = WorktreeLocker(
      runner: FailingRunner(base: GitCommandRunner(launchEnvironment: environment), fails: GitCommand.worktreeUnlock(path: copy.path)))

    let result = try await failing.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)
    let afterFailure = try lockReason(of: copy)
    let atExit = try await locker.handOver(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, from: predecessor, to: successor)

    XCTAssertEqual(result, .lockedForPrevious)
    XCTAssertEqual(afterFailure, "locked " + WorktreeLocker.reason(agentID: predecessor))
    XCTAssertEqual(atExit, .lockedForNext)
    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: successor))
  }

  /// Review H2: agent A's unlock (after A exited) lists A's lock, and — before it unlocks — a
  /// relaunch releases A's lock and locks the copy for agent B. A's unlock must not then remove B's
  /// lock: every lock/unlock of one copy runs one at a time.
  func testAnUnlockPausedBetweenListAndUnlockNeverRemovesALaterAgentsLock() async throws {
    let copy = try await makeCopy()
    let (paused, pausedSignal) = AsyncStream<Void>.makeStream()
    let (resume, resumeSignal) = AsyncStream<Void>.makeStream()
    let pausing = PausingRunner(
      base: GitCommandRunner(launchEnvironment: environment), before: ["worktree", "unlock"],
      paused: pausedSignal, resume: resume)
    let slowLocker = WorktreeLocker(runner: pausing)
    let locker = WorktreeLocker(launchEnvironment: environment)
    let (agentA, agentB) = (agent, otherAgent)
    try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agentA)

    let exitUnlock = Task {
      try await slowLocker.unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agentA)
    }
    for await _ in paused { break }
    let relaunch = Task {
      try await locker.unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agentA)
      try await locker.lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: agentB)
    }
    // Room for the relaunch to finish first if nothing serializes it.
    try await Task.sleep(for: .seconds(1))
    resumeSignal.yield()
    try await exitUnlock.value
    try await relaunch.value

    XCTAssertEqual(try lockReason(of: copy), "locked " + WorktreeLocker.reason(agentID: agentB))
  }
}

/// Runs git for real, but waits for a signal right before the first call starting with `before`.
private struct PausingRunner: GitCommandRunning {
  let base: GitCommandRunner
  let before: [String]
  let paused: AsyncStream<Void>.Continuation
  let resume: AsyncStream<Void>

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    if arguments.starts(with: before) {
      paused.yield()
      for await _ in resume { break }
    }
    return try await base.run(arguments, in: directory, standardInput: standardInput)
  }
}

/// Runs git for real, but fails one exact command, as git would (a lock that can't be written).
private struct FailingRunner: GitCommandRunning {
  let base: GitCommandRunner
  let fails: [String]

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    if arguments == fails { throw CocoaError(.fileWriteNoPermission) }
    return try await base.run(arguments, in: directory, standardInput: standardInput)
  }
}

/// Runs git for real, but the first run of one exact command hangs until it is cancelled (git stuck on a
/// credential or an fsmonitor); later runs go through.
private final class HangOnceRunner: GitCommandRunning, @unchecked Sendable {
  let base: GitCommandRunner
  let hangs: [String]
  private let hung = LockedBox(false)

  /// Whether the hung command was reached (the timeout did not fire before it).
  var hasHung: Bool { hung.get() }

  init(base: GitCommandRunner, hangs: [String]) {
    self.base = base
    self.hangs = hangs
  }

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    try await base.run(arguments, in: directory, standardInput: standardInput)
  }

  func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    if arguments == hangs, !hung.get() {
      hung.set(true)
      try await Task.sleep(for: .seconds(60))
    }
    return try await base.runCancellable(arguments, in: directory)
  }
}
