import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// V1h delta 1 (Claude Code 2.1.295): after a `Stop` that listed background tasks, Claude starts a turn
/// on its own whenever one finishes — the handoff turn's end included — and that turn's work is in no
/// handoff. A run whose Claude predecessor starts one goes back to the safe point with its own reason, as
/// a Codex goal's does: at the look right after the capture, at the last look before the cutover, or at
/// any step (A9). It is never "You typed", a banner or a failure. Like a goal's, it counts: the second
/// rollback in a row for a turn the agent started on its own — a background task's or a goal's — holds
/// every rotation until Try Again (review-cl1b): a Monitor starts a turn for every event, and each try
/// costs a handoff turn.
final class BackgroundTaskTurnTests: XCTestCase {
  private let reason = RotationRollback.backgroundTaskTurn

  /// Back at the safe point with nothing ended but the fresh session: no cutover, no retire, no failure.
  /// `rollback`: the run's own-turn reason. Only the session's own work after its handoff shows on the pane (Q121).
  private func assertBackAtTheSafePoint(
    _ status: RotationStatus?, _ fixture: RotationFixture, successorStarted: Bool = true,
    as rollback: RotationRollback = .backgroundTaskTurn, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(status, "the run never ended", file: file, line: line)
    XCTAssertEqual(status.phase, .awaitingSafePoint, file: file, line: line)
    XCTAssertEqual(status.wait, .notAtPrompt(rollback.description), file: file, line: line)
    XCTAssertEqual(
      status.lastRollback, rollback == .keptWorkingAfterHandoff ? rollback : nil, "a hold, not a failure banner",
      file: file, line: line)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired: \(log)", file: file, line: line)
    if successorStarted {
      XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)", file: file, line: line)
    } else {
      XCTAssertTrue(log.contains("release#1") && !log.contains { $0.hasPrefix("launch#") }, "\(log)", file: file, line: line)
    }
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0, file: file, line: line)
    XCTAssertFalse(guards.isStoppedByUser, "no one typed", file: file, line: line)
    XCTAssertEqual(guards.goalRollbacks, 1, "a turn the agent started on its own", file: file, line: line)
    let active = try await fixture.lineage().activeGeneration
    XCTAssertEqual(active, .first, file: file, line: line)
  }

  /// ⟲ review-rot4 MUST-1: the agent wrote its handoff and then its turn went on under the same prompt — for a
  /// teammate's notice or message, a Stop hook, or work of its own — so the turn's end holds no handoff and the
  /// earlier one is stale. The turn watch says so (`wentOnAfterItsReply`), and the run goes back to the safe point
  /// as for any turn the agent started on its own: no successor, nothing retired, no failed try. The second one in
  /// a row holds until Try Again, so at most two handoff turns are spent.
  func testAnAgentThatWentOnAfterItsHandoffGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.wentOnAfterItsReply)

    let first = await fixture.rotateFullyWithin()
    try await assertBackAtTheSafePoint(first, fixture, successorStarted: false, as: .keptWorkingAfterHandoff)

    let second = await fixture.rotateFullyWithin()
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .keptWorkingAfterHandoff, "the second in a row holds until Try Again, in its own words")
    await expectEqual(await fixture.control.writes.count, 2, "two handoff requests were typed, no more")
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)
  }

  /// ⟲ The words name Claude — never Codex's goal — and no cause: a finished background task, a cron or
  /// `/loop` fire and an auto-continuation share them (Q93, review-cl3b SHOULD-2). They go to the lineage journal
  /// and the run's wait, and read cleanly inside the wait's own parentheses.
  func testTheReasonNamesClaude() {
    XCTAssertEqual(reason.description, "Claude started a turn on its own")
    XCTAssertEqual(
      RotationWait.notAtPrompt(reason.description).description,
      "Rotating when the agent pauses (Claude started a turn on its own).")
  }

  /// ⟲ A completion turn running at the last look sends the run back to the safe point: the cutover
  /// never happens.
  func testACompletionTurnAtTheLastLookGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .backgroundTaskTurnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture)
  }

  /// ⟲ A completion turn right after the handoff turn is seen before anything is saved or launched.
  func testACompletionTurnAfterTheHandoffLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.backgroundTaskTurnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, successorStarted: false)
    await expectEqual(await fixture.launcher.requests.count, 0)
    await expectEqual(await fixture.archive.handoffs.count, 0, "nothing saved")
  }

  /// ⟲ A9: a completion turn Claude starts in the predecessor during the run rolls it back with its own
  /// reason — not "You typed".
  func testACompletionTurnDuringTheRunGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let predecessor = AgentRef(agentID: fixture.agent, generation: .first)
    await fixture.control.setOnWrite { await coordinator.activity(.backgroundTaskTurnStarted, of: predecessor) }

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, successorStarted: false)
  }

  // MARK: The hold (review-cl1b: the rotation loop)

  /// ⟲ Chase's own Rotate Now goes back to the safe point after a background task's rollback and tries
  /// once more; the second in a row holds it with its own words, Try Again and Not Now, and nothing more is
  /// typed until Try Again, which starts the count over.
  func testTheSecondBackgroundTaskRollbackInARowHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.backgroundTaskTurnRunning, .backgroundTaskTurnRunning])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let first = await fixture.runEnd()
    XCTAssertEqual(first?.wait, .notAtPrompt(reason.description))

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let second = await fixture.runEnd()
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .backgroundTasksKeepWorking)
    XCTAssertEqual(
      RotationWait.backgroundTasksKeepWorking.description,
      "Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.")
    await expectEqual(await fixture.control.writes.count, 2)

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(held.wait, .backgroundTasksKeepWorking)
    let due = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(due.wait, .backgroundTasksKeepWorking, "the policy holds a due automatic rotation")
    await expectEqual(await fixture.control.writes.count, 2, "a held rotation types nothing")

    await fixture.coordinator.command(.tryAgain)
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let retried = await fixture.runEnd()
    XCTAssertEqual(retried?.phase, .rotated)
  }

  /// ⟲ A goal's rollback and a background task's count together; the hold speaks for the latest.
  func testAGoalAndABackgroundTaskRollbackCountTogether() async throws {
    for (looks, wait) in [
      ([TurnSettle.turnRunning, .backgroundTaskTurnRunning], RotationWait.backgroundTasksKeepWorking),
      ([.backgroundTaskTurnRunning, .turnRunning], .goalKeepsWorking),
    ] {
      // A Codex session: a goal's turn is Codex's, and the count is the same whichever kind came first.
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.control.queueTurnLooks(looks)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
      _ = await fixture.runEnd()
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      let second = await fixture.runEnd()
      XCTAssertEqual(second?.wait, wait, "\(looks)")
    }
  }

  /// ⟲ Ruling change, b6 10-11 (was: "the background-task hold never stops a move the agent can't run a turn
  /// in", review-cx3 SF1): the hold stands when the session turns full with no click. A full session does start
  /// turns, they fail at once, and each try would cost a fresh session. Start Fresh Session is the way out.
  func testTheBackgroundTaskHoldStandsWhenTheSessionTurnsFull() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.backgroundTaskTurnRunning, .backgroundTaskTurnRunning])
    _ = await fixture.rotateFullyWithin()
    let held = await fixture.rotateFullyWithin()
    XCTAssertEqual(held?.wait, .backgroundTasksKeepWorking)

    let full = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
    _ = await fixture.runEnd(within: 1)
    XCTAssertEqual(full.phase, .pending, "the full context's built handoff started by itself")
    XCTAssertEqual(full.wait, .askFirst, "a full context asks first on every setting (Q115)")
    await expectEqual(await fixture.launcher.requests.count, 0)

    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    let fresh = await fixture.runEnd()
    XCTAssertEqual(fresh?.phase, .rotated, "the hold swallowed Start Fresh Session")
  }
}
