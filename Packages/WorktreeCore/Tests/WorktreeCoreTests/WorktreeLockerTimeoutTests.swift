import XCTest
import GitPanelCore
@testable import WorktreeCore

/// Review L-B: a relaunch holds its conversation reservation across the copy's unlock and lock, so a
/// git call that hangs there must end at the locker's timeout — and be stopped, not abandoned.
final class WorktreeLockerTimeoutTests: XCTestCase {
  private static let repo = "/private/tmp/worktreelocker-timeout-\(UUID().uuidString)/repo"
  private static let copy = repo + ".worktrees/fix"
  private static let timeout: Duration = .milliseconds(200)
  private static let budget: TimeInterval = 5

  private func runner(hanging command: [String]) -> HangingRunner {
    let fake = FakeGitRunner(replies: [
      GitCommand.worktreeList(): .output(
        "worktree \(Self.repo)\0HEAD abc\0branch refs/heads/main\0\0"
          + "worktree \(Self.copy)\0HEAD abc\0branch refs/heads/cos/fix\0locked \(WorktreeLocker.reason(agentID: agent))\0\0"),
    ])
    return HangingRunner(base: fake, hanging: command)
  }

  private let agent = UUID()

  func testAHungLockEndsAtTheTimeout() async {
    let runner = runner(hanging: ["worktree", "lock"])
    let startedAt = Date()
    do {
      try await WorktreeLocker(runner: runner, timeout: Self.timeout)
        .lock(path: Self.copy, repositoryToplevel: Self.repo, agentID: UUID())
      XCTFail("expected lockFailed")
    } catch {
      guard case .lockFailed(Self.copy, let detail)? = error as? WorktreeError else { return XCTFail("got \(error)") }
      XCTAssertTrue(detail.contains("didn't answer"), detail)
    }
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.budget)
    XCTAssertTrue(runner.wasCancelled.get(), "the hung git must be stopped")
  }

  func testAHungUnlockEndsAtTheTimeout() async {
    let runner = runner(hanging: ["worktree", "unlock"])
    let startedAt = Date()
    do {
      try await WorktreeLocker(runner: runner, timeout: Self.timeout)
        .unlock(path: Self.copy, repositoryToplevel: Self.repo, agentID: agent)
      XCTFail("expected unlockFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .unlockFailed(path: Self.copy))
    }
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), Self.budget)
    XCTAssertTrue(runner.wasCancelled.get(), "the hung git must be stopped")
  }
}

/// Delegates to a fake; `hanging` never answers until its task is cancelled (only through the
/// cancellable path — a plain `run` of it would hang for good).
private struct HangingRunner: GitCommandRunning {
  let base: FakeGitRunner
  let hanging: [String]
  let wasCancelled = LockedBox(false)

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    guard arguments.starts(with: hanging) else { return try await base.run(arguments, in: directory, standardInput: standardInput) }
    try? await Task.sleep(for: .seconds(30))
    throw GitProcessFailure(arguments: arguments, exitStatus: 1, standardError: "plain run of a hung command")
  }

  func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    guard arguments.starts(with: hanging) else { return try await base.run(arguments, in: directory) }
    do {
      try await Task.sleep(for: .seconds(60))
    } catch {
      wasCancelled.set(true)
      throw error
    }
    return GitProcessResult(standardOutput: Data(), standardError: "", exitStatus: 0)
  }
}

/// Final review L4: durations read as plain English.
final class SpokenDurationTests: XCTestCase {
  func testWholeAndFractionalSecondsReadNaturally() {
    XCTAssertEqual(Duration.seconds(1).spokenSeconds, "1 second")
    XCTAssertEqual(Duration.seconds(120).spokenSeconds, "120 seconds")
    XCTAssertEqual(Duration.milliseconds(200).spokenSeconds, "0.2 seconds")
  }

  func testTimeoutMessagesUseIt() {
    XCTAssertTrue(WorktreeAddTimedOut(timeout: .seconds(1)).message.contains("within 1 second,"))
  }
}
