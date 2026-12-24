import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// Chase's Q121 (2026-10-12): when a session writes its handoff and then keeps working — a teammate's message it
/// answers, a Stop hook, its own work — CommandOS drops that handoff and asks again at the next pause, in words of
/// its own: "This session kept working after its handoff." Before, it used Claude's own-turn words ("Claude
/// started a turn on its own"), which read as a finished background task.
final class KeptWorkingAfterHandoffTests: XCTestCase {
  /// ⟲ The words, word for word: the banner line, the journal's fragment (it reads cleanly in the wait's
  /// parentheses), and the hold after two in a row. A turn Claude starts on its own keeps its own words.
  func testTheWords() {
    XCTAssertEqual(RotationRollback.keptWorkingText, "This session kept working after its handoff.")
    XCTAssertEqual(RotationRollback.keptWorkingAfterHandoff.description, "this session kept working after its handoff")
    XCTAssertEqual(
      RotationWait.notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description).description,
      "Rotating when the agent pauses (this session kept working after its handoff).")
    XCTAssertEqual(
      RotationWait.keptWorkingAfterHandoff.description,
      "This session kept working after its handoff. Rotation is paused — click Try Again when it is done.")
    XCTAssertEqual(RotationRollback.backgroundTaskTurn.description, "Claude started a turn on its own")
  }

  /// ⟲ It is no failure and no input of the owner's; the run goes back to the safe point, and it shows there.
  func testItIsAnOwnTurnThatShows() {
    let rollback = RotationRollback.keptWorkingAfterHandoff
    XCTAssertFalse(rollback.countsAsFailure)
    XCTAssertFalse(rollback.isOwnersInput)
    XCTAssertTrue(rollback.goesBackToTheSafePoint)
    XCTAssertTrue(rollback.isShown)
    let once = RotationGuards.none.recordingRollback(rollback)
    XCTAssertEqual(once.goalRollbacks, 1)
    XCTAssertNil(once.retryHold)
    XCTAssertEqual(once.recordingRollback(rollback).retryHold, .keptWorkingAfterHandoff)
    XCTAssertEqual(
      once.recordingRollback(.backgroundTaskTurn).retryHold, .backgroundTasksKeepWorking,
      "the hold speaks for the latest rollback")
    XCTAssertEqual(
      RotationGuards.none.recordingRollback(.backgroundTaskTurn).recordingRollback(rollback).retryHold,
      .keptWorkingAfterHandoff)
  }

  /// ⟲ Both ways the run learns of it give these words: the handoff turn went on under the same prompt
  /// (`wentOnAfterItsReply`), and the session's main chain did something after the handoff was taken
  /// (`activitySinceHandoff`, at the look before the launch or before the cutover).
  func testBothWaysTheRunLearnsOfItUseTheseWords() async throws {
    let wentOn = try await RotationFixture.make()
    wentOn.turnEnds.setHandoff(.wentOnAfterItsReply)
    let first = await wentOn.rotateFullyWithin()
    XCTAssertEqual(first?.lastRollback, .keptWorkingAfterHandoff)
    XCTAssertEqual(first?.phase, .awaitingSafePoint)

    for looks: [TurnSettle] in [[.activitySinceHandoff], [.settled, .activitySinceHandoff]] {
      let fixture = try await RotationFixture.make()
      await fixture.control.queueTurnLooks(looks)
      let ended = await fixture.rotateFullyWithin()
      XCTAssertEqual(ended?.lastRollback, .keptWorkingAfterHandoff, "\(looks)")
    }
  }

  /// ⟲ The next run's start clears the words: they belong to the safe point only.
  func testTheNextRunClearsThem() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.wentOnAfterItsReply)
    _ = await fixture.rotateFullyWithin()
    fixture.turnEnds.setHandoff(.handoff(status: "done"))
    let rotated = await fixture.rotateFullyWithin()
    XCTAssertEqual(rotated?.phase, .rotated)
    XCTAssertNil(rotated?.lastRollback)
  }
}
