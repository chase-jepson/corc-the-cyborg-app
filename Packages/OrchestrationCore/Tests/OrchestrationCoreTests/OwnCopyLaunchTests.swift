import Foundation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Plan §3b S1 + §3c R1: record → create → lock → spawn, and on any failure unlock → roll back →
/// forget, keeping a copy (and its record) that can't be rolled back. Steps are fakes that log.
final class OwnCopyLaunchTests: XCTestCase {
  private struct StepFailed: Error, Equatable {
    let step: String
  }

  private static let worktree = AgentWorktree(
    path: "/private/tmp/demo.worktrees/fix", branch: "cos/fix", baseCommit: "abc", baseBranch: "main",
    launchDirectory: "/private/tmp/demo.worktrees/fix", repositoryToplevel: "/private/tmp/demo")
  private static let paneID = UUID()

  /// Every step logs its name; a step named in `failing` throws `StepFailed(step:)` instead.
  private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    let failing: Set<String>
    var createLeavesCopy = false

    init(failing: Set<String> = []) {
      self.failing = failing
    }

    var log: [String] { lock.withLock { entries } }

    func step(_ name: String) throws {
      lock.withLock { entries.append(name) }
      if failing.contains(name) { throw StepFailed(step: name) }
    }

    var steps: OwnCopyLaunchSteps {
      OwnCopyLaunchSteps(
        checkSavedSessions: { try self.step("checkSavedSessions") },
        createCopy: { record in
          try self.step("prepareCopy")
          try await record(OwnCopyLaunchTests.worktree)
          try self.step("createCopy")
          return OwnCopyLaunchTests.worktree
        },
        saveDescriptor: { worktree in
          XCTAssertEqual(worktree, OwnCopyLaunchTests.worktree)
          try self.step("saveDescriptor")
        },
        forgetDescriptor: { try self.step("forgetDescriptor") },
        lockCopy: { _ in try self.step("lockCopy") },
        unlockCopy: { _ in try self.step("unlockCopy") },
        rollBackCopy: { _ in try self.step("rollBackCopy") },
        spawn: { _ in
          try self.step("spawn")
          return OwnCopyLaunchTests.paneID
        },
        createLeftCopyBehind: { _ in self.createLeavesCopy })
    }
  }

  private func runExpectingFailure(_ script: Script) async -> Error? {
    do {
      _ = try await OwnCopyLaunch.run(script.steps)
      XCTFail("expected the launch to fail")
      return nil
    } catch {
      return error
    }
  }

  func testRecordsTheCopyBeforeCreatingItThenLocksThenSpawns() async throws {
    let script = Script()
    let launched = try await OwnCopyLaunch.run(script.steps)
    XCTAssertEqual(launched.id, Self.paneID)
    XCTAssertEqual(launched.worktree, Self.worktree)
    XCTAssertEqual(script.log, ["checkSavedSessions", "prepareCopy", "saveDescriptor", "createCopy", "lockCopy", "spawn"])
  }

  func testUnreadableSavedSessionsRefusesBeforeAnyCopyIsMade() async {
    let script = Script(failing: ["checkSavedSessions"])
    let error = await runExpectingFailure(script)
    guard case .savedSessionsUnreadable(let cause)? = error as? OwnCopyLaunchError else {
      return XCTFail("got \(String(describing: error))")
    }
    XCTAssertEqual(cause as? StepFailed, StepFailed(step: "checkSavedSessions"))
    XCTAssertEqual(script.log, ["checkSavedSessions"])
  }

  func testFailedRecordCreatesNothing() async {
    let script = Script(failing: ["saveDescriptor"])
    let error = await runExpectingFailure(script)
    XCTAssertEqual(error as? StepFailed, StepFailed(step: "saveDescriptor"))
    XCTAssertFalse(script.log.contains("createCopy"))
  }

  func testFailedCreateThatLeftNothingForgetsTheRecord() async {
    let script = Script(failing: ["createCopy"])
    _ = await runExpectingFailure(script)
    XCTAssertEqual(script.log.last, "forgetDescriptor")
  }

  /// A leftover copy stays recorded, so CommandOS still knows it made it.
  func testFailedCreateThatLeftACopyKeepsTheRecord() async {
    let script = Script(failing: ["createCopy"])
    script.createLeavesCopy = true
    _ = await runExpectingFailure(script)
    XCTAssertFalse(script.log.contains("forgetDescriptor"))
  }

  func testFailedLockRollsBackAndForgetsWithoutSpawning() async {
    let script = Script(failing: ["lockCopy"])
    let error = await runExpectingFailure(script)
    XCTAssertEqual(error as? StepFailed, StepFailed(step: "lockCopy"))
    XCTAssertEqual(Array(script.log.suffix(3)), ["lockCopy", "rollBackCopy", "forgetDescriptor"])
    XCTAssertFalse(script.log.contains("spawn"))
  }

  /// The copy is unlocked BEFORE rollback — rollback refuses a locked copy.
  func testFailedSpawnUnlocksRollsBackAndForgets() async {
    let script = Script(failing: ["spawn"])
    let error = await runExpectingFailure(script)
    XCTAssertEqual(error as? StepFailed, StepFailed(step: "spawn"))
    XCTAssertEqual(Array(script.log.suffix(4)), ["spawn", "unlockCopy", "rollBackCopy", "forgetDescriptor"])
  }

  func testCopyThatCannotBeRolledBackIsKeptWithItsRecord() async {
    let script = Script(failing: ["spawn", "rollBackCopy"])
    let error = await runExpectingFailure(script)
    guard case .failedLeavingCopy(let path, let cause)? = error as? OwnCopyLaunchError else {
      return XCTFail("got \(String(describing: error))")
    }
    XCTAssertEqual(path, Self.worktree.path)
    XCTAssertEqual(cause as? StepFailed, StepFailed(step: "spawn"))
    XCTAssertFalse(script.log.contains("forgetDescriptor"))
  }
}
