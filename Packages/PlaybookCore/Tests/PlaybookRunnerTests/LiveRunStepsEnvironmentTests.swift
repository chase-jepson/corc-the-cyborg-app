import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import XCTest

@testable import PlaybookRunner

/// Review L2 (the Playbooks part): step 3 (`checkCLI`) and step 8 (`runAgent`) read the login
/// environment, which at launch waits for the login shell (up to 15 s). They wait on a thread of
/// their own, never one of the shared pool's few threads, which every other task needs.
final class LiveRunStepsEnvironmentTests: XCTestCase {
  private let account = Subscription(provider: .claude, workspace: .personal)

  /// ⟲ More steps than the pool has threads wait for an environment that is not there yet; other
  /// async work still runs. Once it is there, every step ends (here each fails at once: the CLI
  /// and the copy do not exist).
  func testStepsWaitingForTheLoginEnvironmentDoNotStallOtherAsyncWork() throws {
    let scratch = try PB2bScratch()
    defer { scratch.remove() }
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))))
    defer { lock.release() }
    let resolver = GatedResolver()
    defer { resolver.open() }  // never leave steps blocked after the test
    let steps = liveSteps(lock: lock, launchEnvironment: ProcessLaunchEnvironment(resolver: resolver), scratch: scratch)
    let launch = AgentLaunch(
      account: account, model: "haiku", cliVersion: "2.1.286 (Claude Code)",
      launchDirectory: scratch.url("no-such-copy"), prompt: Data("Audit.".utf8), timeLimit: 60,
      environmentTag: UUID().uuidString)
    let account = self.account
    let burst = (ProcessInfo.processInfo.activeProcessorCount + 1) * 2
    let finished = DispatchSemaphore(value: 0)
    for index in 0..<burst {
      Task.detached {
        if index.isMultiple(of: 2) {
          _ = try? await steps.checkCLI(account: account, model: "haiku")
        } else {
          _ = try? await steps.runAgent(
            launch, control: PlaybookRunControl(), didStart: { _ in }, didRecordDescendants: { _ in })
        }
        finished.signal()
      }
    }
    let other = DispatchSemaphore(value: 0)

    Task.detached { other.signal() }

    XCTAssertEqual(other.wait(timeout: .now() + 3), .success, "steps waiting for the environment stalled the pool")
    XCTAssertEqual(finished.wait(timeout: .now()), .timedOut, "a step ended before the environment was there")
    resolver.open()
    let deadline = DispatchTime.now() + 20
    let finishedInTime = (0..<burst).prefix(while: { _ in finished.wait(timeout: deadline) == .success }).count
    XCTAssertEqual(finishedInTime, burst, "a step never ended")
  }

  private func liveSteps(
    lock: SchedulerLockHandle, launchEnvironment: ProcessLaunchEnvironment, scratch: PB2bScratch
  ) -> LivePlaybookRunSteps {
    let agent = AgentAccount(
      subscription: account, executablePath: scratch.url("bin/no-such-claude").path,
      configHome: scratch.url("claude-home").path)
    let environment = PlaybookRunEnvironment(
      lock: lock, copies: GitPlaybookCopies(launchEnvironment: launchEnvironment), launchEnvironment: launchEnvironment,
      accounts: [agent], defaultClaudeConfigHome: nil, timeZone: TimeZone(identifier: "UTC")!)
    let request = PlaybookRunRequest(
      key: PlaybookKey(repository: scratch.url("repo").path, projectSubpath: "", id: "audit"),
      project: scratch.url("repo"), trigger: .runNow, slot: nil, dayKey: "2026-10-01",
      timeZone: TimeZone(identifier: "UTC")!)
    let account = self.account
    return LivePlaybookRunSteps(
      environment: environment, request: request, decide: { _, _ in .run(account: account, model: "haiku") })
  }
}

/// A login shell that has not answered: `resolve` waits until the test opens it (at most 30 s).
private final class GatedResolver: UserEnvironmentResolving, @unchecked Sendable {
  private let condition = NSCondition()
  private var isOpen = false

  func resolve() -> UserEnvironmentResolution {
    let deadline = Date(timeIntervalSinceNow: 30)
    condition.withLock {
      while !isOpen, condition.wait(until: deadline) {}
    }
    return UserEnvironmentResolution(environment: ["HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin:/bin"])
  }

  func open() {
    condition.withLock {
      isOpen = true
      condition.broadcast()
    }
  }
}
