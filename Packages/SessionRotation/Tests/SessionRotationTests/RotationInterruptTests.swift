import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-f5d L-a: F5 stops only its own move's run. `interrupt(_:ifRunning:)` checks the run's reason in
/// the coordinator, where the run is: a run of another reason that started first — the owner's Rotate Now
/// queued ahead of F5's stop — goes on.
///
/// review-rot2 LOW-1: the App sends F5's stop through the agent's one ordered pipeline, with
/// `interruptWithoutWaiting(_:ifRunning:)`: the same check, but it never waits for the run to end, so input
/// queued behind the stop — a Claude turn's record that the stopped run waits for — still reaches the run.
final class RotationInterruptTests: XCTestCase {
  private let work = RotationTarget(account: .claudeWork, model: "opus")

  /// ⟲ The owner's Rotate Now is running when F5's stop of a usage move comes up: it finishes.
  func testAnInterruptForAnotherReasonLeavesTheRunGoing() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.coordinator.status.phase, .requestingHandoff)

    await fixture.coordinator.interrupt(.cancelled, ifRunning: .usageNear)
    fixture.turnEnds.release.signal()
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    XCTAssertNil(status.lastRollback)
  }

  /// The usage move's own run rolls back as cancelled.
  func testAnInterruptForTheRunsReasonRollsItBack() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, usage: .near(work)))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.coordinator.status.reason, .usageNear)

    await fixture.coordinator.interrupt(.cancelled, ifRunning: .usageNear)
    let status = await fixture.coordinator.status
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertEqual(status.lastRollback, .cancelled)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  // MARK: review-rot2 LOW-1

  /// A usage move's run in its handoff turn: the request typed, the reply not in yet.
  private func usageMoveInItsHandoffTurn() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, usage: .near(work)))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.coordinator.status.reason, .usageNear)
    return fixture
  }

  /// Waits (≤ 10 s) until the stopped run has let the predecessor go and waits on the clock for the record.
  private func waitForTheRecordWait(_ fixture: RotationFixture) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if await fixture.log.contains("release#1"), fixture.clock.hasSleeper(dueWithin: RotationCoordinator.ownTurnRecordWait) {
        return true
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
  }

  /// ⟲ review-rot2 P1: a cron fire's line stops the usage move's run, which waits for the line's record. F5's
  /// stop of that move comes up next in the pipeline, and the record behind it. The stop returns at once, so
  /// the record reaches the run within its wait, on a clock that stands still: Claude's own turn. Before, the
  /// stop waited for the run, the record waited behind it, the wait ran out, and the owner was blamed.
  func testAStopFromThePipelineLetsTheRecordBehindItThrough() async throws {
    let fixture = try await usageMoveInItsHandoffTurn()
    let (coordinator, predecessor) = (fixture.coordinator, fixture.first)
    await coordinator.activity(.turnStarted(prompt: ""), of: predecessor)
    let isWaiting = await waitForTheRecordWait(fixture)
    XCTAssertTrue(isWaiting, "the run never stopped, or never waited for the record")

    // The App's pipeline: one input after another, each awaited before the next.
    let pipeline = Task {
      await coordinator.interruptWithoutWaiting(.cancelled, ifRunning: .usageNear)
      await coordinator.activity(.backgroundTaskTurnStarted, of: predecessor)
    }
    let ended = await fixture.runEnd(within: 5)
    if ended == nil {
      // The record never came: free the run, so no test is left waiting on the clock.
      fixture.clock.advance(by: 60)
      _ = await fixture.runEnd(within: 5)
    }
    await pipeline.value

    let status = try XCTUnwrap(ended, "the record waited behind the stop until the run's wait ran out")
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description))
    XCTAssertNil(status.lastRollback, "a hold, not a banner")
    let guards = await coordinator.guards
    XCTAssertFalse(guards.isStoppedByUser, "no one typed")
    XCTAssertFalse(fixture.statuses.all.contains { $0.lastRollback == .youTyped }, "the owner was blamed")
  }

  /// ⟲ The stop that returns at once checks the run's reason too: the owner's Rotate Now goes on.
  func testAStopWithoutWaitingForAnotherReasonLeavesTheRunGoing() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    await expectTrue(await fixture.turnEnds.entered.wait())

    await fixture.coordinator.interruptWithoutWaiting(.cancelled, ifRunning: .usageNear)
    fixture.turnEnds.release.signal()
    let status = try await unwrap(await fixture.runEnd())
    XCTAssertEqual(status.phase, .rotated)
    XCTAssertNil(status.lastRollback)
  }

  /// ⟲ The usage move's own run rolls back as cancelled, on its own task.
  func testAStopWithoutWaitingForTheRunsReasonRollsItBack() async throws {
    let fixture = try await usageMoveInItsHandoffTurn()

    await fixture.coordinator.interruptWithoutWaiting(.cancelled, ifRunning: .usageNear)
    let status = try await unwrap(await fixture.runEnd())
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertEqual(status.lastRollback, .cancelled)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    await expectEqual(await fixture.launcher.requests.count, 0, "a successor started")
  }

  // MARK: review-rot2 LOW-1 (the rollback's window)

  /// ⟲ An owner Rotate To reaches the coordinator while a stopped run has not ended (here a cron fire's line
  /// stopped it, and it waits on the clock for the record): the request is kept, and it starts at the next
  /// observation. Before, `rotate(to:)` dropped it, with no banner and no notice.
  func testARotateToDuringARollbackStartsAtTheNextObservation() async throws {
    let fixture = try await usageMoveInItsHandoffTurn()
    let (coordinator, predecessor) = (fixture.coordinator, fixture.first)
    await coordinator.activity(.turnStarted(prompt: ""), of: predecessor)
    let isWaiting = await waitForTheRecordWait(fixture)
    XCTAssertTrue(isWaiting, "the run never stopped, or never waited for the record")

    await coordinator.rotate(to: .claudeWork, model: "opus", reason: .owner, handoff: .agentWritten)
    await coordinator.activity(.backgroundTaskTurnStarted, of: predecessor)
    let stopped = await fixture.runEnd(within: 5)
    if stopped == nil {
      fixture.clock.advance(by: 60)
      _ = await fixture.runEnd(within: 5)
    }
    XCTAssertNotNil(stopped, "the stopped run never ended")

    fixture.turnEnds.setHandoff(.handoff(status: "working"))
    await coordinator.observe(fixture.observation(fraction: 0.1))
    let status = await fixture.runEnd(within: 10)
    XCTAssertEqual(status?.phase, .rotated, "the owner's Rotate To was dropped")
    await expectEqual(await fixture.launcher.requests.count, 1)
  }

  /// A run that is NOT stopping still drops a Rotate To: it goes on, and no request is left behind.
  func testARotateToDuringARunThatIsNotStoppingIsStillDropped() async throws {
    let fixture = try await usageMoveInItsHandoffTurn()
    await fixture.coordinator.rotate(to: .claudeWork, model: "opus", reason: .owner, handoff: .agentWritten)
    fixture.turnEnds.release.signal()
    let status = await fixture.runEnd(within: 10)
    XCTAssertEqual(status?.phase, .rotated)
    let left = await fixture.coordinator.request
    XCTAssertNil(left, "a request outlived the run")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.1))
    _ = await fixture.runEnd(within: 5)
    await expectEqual(await fixture.launcher.requests.count, 1, "a dropped request started a second rotation")
  }

  /// ⟲ review-rot2 LOW-2: the owner's Rotate Now run is stopped by a Claude turn of its own (own-turn rollback,
  /// which re-queues the run's plan). A Rotate To the owner sent while it stopped is the newer request: it survives.
  func testARollbackKeepsANewerRotateToOverTheStoppedRunsPlan() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    await expectTrue(await fixture.turnEnds.entered.wait())
    let (coordinator, predecessor) = (fixture.coordinator, fixture.first)
    await coordinator.activity(.turnStarted(prompt: ""), of: predecessor)
    let isWaiting = await waitForTheRecordWait(fixture)
    XCTAssertTrue(isWaiting, "the run never stopped, or never waited for the record")

    await coordinator.rotate(to: .codexPersonal, model: "gpt-6-sol", reason: .owner, handoff: .agentWritten)
    await coordinator.activity(.backgroundTaskTurnStarted, of: predecessor)
    let ended = await fixture.runEnd(within: 5)
    if ended == nil {
      fixture.clock.advance(by: 60)
      _ = await fixture.runEnd(within: 5)
    }
    XCTAssertNotNil(ended, "the stopped run never ended")
    let kept = await coordinator.request
    XCTAssertEqual(kept?.target?.account, .codexPersonal, "the stopped run's plan replaced the newer Rotate To")
  }
}
