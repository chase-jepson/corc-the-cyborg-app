import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark6 item 8 (headed-mark, live): words a hold showed that weren't true of it.
final class HoldWordsTests: XCTestCase {
  private let python = ProtectedOperation(kind: .process, name: "Python", pid: 4_242)

  /// ⟲ 8a, mutant "the old words": the hourly cap counts every automatic try, one that went back too, so its words never say the session rotated. Live, it showed on a session that had
  /// never rotated.
  func testTheHourlyCapSaysTriedToRotate() {
    XCTAssertEqual(RotationWait.hourlyLimit.description, "This session tried to rotate too often in the last hour; rotation is held.")
  }

  /// 8c, checked: the retry hold's count is true. It counts two retried rollbacks in a row of any kind together (lane-proc R1), so one rollback for a process and then one
  /// background-task turn hold, as live. The words speak for the latest one, as built (`RetryBoundTests.testTwoCountedRollbacksOfAnyKindGiveTheHold`): there that reads "Claude keeps
  /// starting turns on its own" after one such turn. Listed for the owner, not changed here.
  func testTheRetryHoldCountsTwoRollbacksOfAnyKind() {
    let mixed = RotationGuards.none.recordingRollback(.backgroundProcessesStarted([python])).recordingRollback(.backgroundTaskTurn)
    XCTAssertEqual(mixed.goalRollbacks, 2)
    XCTAssertEqual(mixed.retryHold, .backgroundTasksKeepWorking)
    XCTAssertNil(RotationGuards.none.recordingRollback(.backgroundTaskTurn).retryHold, "one rollback holds nothing")
  }
}
