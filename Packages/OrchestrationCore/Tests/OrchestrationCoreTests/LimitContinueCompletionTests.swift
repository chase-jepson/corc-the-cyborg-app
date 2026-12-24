import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// The App can still be confirming A's write while its pane reports a later turn and limit B.
/// These signals take the same state-machine and watch path as an ordinary pane drain.
final class LimitContinueCompletionTests: XCTestCase {
  private func oneHitReady() -> LimitWatchHarness {
    let pane = LimitWatchHarness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit()
    pane.tick(at: LimitWatchHarness.resetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(pane.continueOperations.count, 1)
    return pane
  }

  private func twoHitsBeforeACompletes(secondWindow: UsageLimitWindow = .weekly) -> LimitWatchHarness {
    let pane = oneHitReady()
    pane.advance(by: 1)
    pane.send(.promptSubmitted(promptID: "submitted-a", markers: []))
    pane.advance(by: 1)
    pane.failsOnTheLimit(window: secondWindow, resetsAt: pane.now.addingTimeInterval(300))
    XCTAssertEqual(pane.limitHits.count, 2, "the later failed turn starts B on the same pane")
    XCTAssertEqual(pane.typedContinues, 1, "B has not reached its reset")
    XCTAssertEqual(pane.watch.hit?.observedAt, pane.limitHits.last?.observedAt)
    return pane
  }

  func testLateFailureForAStaysOffLaterWaitB() throws {
    let pane = twoHitsBeforeACompletes()
    let before = try XCTUnwrap(pane.banner)
    let a = try XCTUnwrap(pane.continueOperations.first)
    pane.continueOutcome(.notWritten("A was refused after its dispatch"), for: a)
    XCTAssertEqual(pane.banner, before, "A's result must not replace B's owner-facing wait")
  }

  func testLateRecordedADoesNotAnnounceLaterWaitBContinued() throws {
    let pane = twoHitsBeforeACompletes()
    let before = pane.notices.filter { $0.kind == .continued }
    let a = try XCTUnwrap(pane.continueOperations.first)
    pane.continueOutcome(.recorded(at: pane.now), for: a)
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }, before,
      "A's delayed confirmation cannot report that B continued")
  }

  func testTheSameWaitStillReportsItsRecordedAndFailedOutcomes() throws {
    let recorded = oneHitReady()
    let recordedOperation = try XCTUnwrap(recorded.continueOperations.first)
    recorded.continueOutcome(.recorded(at: recorded.now), for: recordedOperation)
    XCTAssertEqual(recorded.notices.filter { $0.kind == .continued }.count, 1)
    XCTAssertTrue(try XCTUnwrap(recorded.banner?.text).contains("continued at"))
    XCTAssertEqual(recorded.typedContinues, 1)

    let failed = oneHitReady()
    let failedOperation = try XCTUnwrap(failed.continueOperations.first)
    failed.continueOutcome(.notWritten("pane refused A"), for: failedOperation)
    XCTAssertTrue(try XCTUnwrap(failed.banner?.text).contains("Pane refused A"))
    XCTAssertEqual(failed.notices.filter { $0.kind == .continued }.count, 0)
    XCTAssertEqual(failed.typedContinues, 1)
  }

  func testBMayFinishAfterItsOwnOperationWhileALateResultIsIgnored() throws {
    let pane = twoHitsBeforeACompletes()
    let a = try XCTUnwrap(pane.continueOperations.first)
    let bReset = try XCTUnwrap(pane.watch.hit?.resetsAt)
    pane.tick(at: bReset.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 2)
    let b = try XCTUnwrap(pane.continueOperations.last)
    XCTAssertNotEqual(a, b)
    let typing = try XCTUnwrap(pane.banner)
    pane.continueOutcome(.notWritten("A failed"), for: a)
    XCTAssertEqual(pane.banner, typing)
    pane.continueOutcome(.recorded(at: pane.now), for: b)
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }.count, 1)
    XCTAssertEqual(pane.typedContinues, 2)
  }

  func testStoppedServiceAndDuplicateCallbackCannotFinishAnOperation() throws {
    let stopped = oneHitReady()
    let old = try XCTUnwrap(stopped.continueOperations.first)
    let before = stopped.banner
    stopped.stopContinueCompletions()
    stopped.continueOutcome(.recorded(at: stopped.now), for: old)
    XCTAssertEqual(stopped.banner, before)
    XCTAssertEqual(stopped.notices.filter { $0.kind == .continued }.count, 0)

    let repeated = oneHitReady()
    let operation = try XCTUnwrap(repeated.continueOperations.first)
    repeated.continueOutcome(.notWritten("one failure"), for: operation)
    let afterFirst = repeated.banner
    repeated.continueOutcome(.recorded(at: repeated.now), for: operation)
    XCTAssertEqual(repeated.banner, afterFirst)
    XCTAssertEqual(repeated.notices.filter { $0.kind == .continued }.count, 0)
  }
}
