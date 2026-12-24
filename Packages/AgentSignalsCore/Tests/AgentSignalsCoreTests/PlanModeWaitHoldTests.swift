import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX8: a fresh session that lost Plan mode waits for the owner. A message typed there would start a turn in default mode, and that turn could edit files. The verdict's one hold.
/// `CodexDoubtPassChainTests` carries it from the control to the write, and `MessagingFakeCLITests` through the delivery loop.
final class PlanModeWaitHoldTests: XCTestCase {
  private let now = Clock.at(10)

  private func holds(_ kind: WriteKind, context: VerdictContext) -> [InjectionHold] {
    AgentInputStateMachine.claudeAtPrompt().injectionVerdict(for: kind, now: now, context: context).holds
  }

  /// ⟲ Mutant: no hold in the verdict. A message waits, and so does anything else that would start the work.
  func testAPlanWaitHoldsAMessageAndContinue() {
    let waiting = openContext(planModeWait: true)
    XCTAssertEqual(holds(.message, context: waiting), [.planModeNotCarried])
    XCTAssertEqual(holds(.continuePrompt, context: waiting), [.planModeNotCarried])
    XCTAssertTrue(holds(.limitContinue, context: waiting).contains(.planModeNotCarried))
  }

  /// ⟲ Mutant: Deliver Now held. It is the owner's own click ("one click sends"), so it passes this hold.
  func testDeliverNowPassesIt() {
    XCTAssertEqual(holds(.deliverNow, context: openContext(planModeWait: true)), [])
  }

  /// ⟲ Mutant: the handoff request held. A rotation of the waiting session starts as it did before this hold: the rotation looks at that verdict for its safe point.
  func testTheHandoffRequestPassesIt() {
    XCTAssertEqual(holds(.handoffRequest, context: openContext(planModeWait: true)), [])
  }

  /// ⟲ Mutant: the hold standing with no wait. A session not in Plan mode is as it was, for every write.
  func testNoWaitHoldsNothing() {
    for kind in WriteKind.allCases {
      XCTAssertFalse(holds(kind, context: openContext()).contains(.planModeNotCarried), "\(kind)")
    }
  }

  /// ⟲ Mutant: an empty input box answering it. The box says nothing about what the owner wants: only the owner's key ends the wait.
  func testAnEmptyBoxDoesNotAnswerIt() {
    let look = ClaudeBoxLook(box: .empty, at: Clock.at(9))
    XCTAssertEqual(holds(.message, context: openContext(claudeBox: look, planModeWait: true)), [.planModeNotCarried])
  }

  /// ⟲ Mutant: `seeing` dropping the wait. Every check after a write's first byte stands on this copy, and it still holds.
  func testACheckAfterTheFirstByteKeepsIt() {
    let later = openContext(planModeWait: true).seeing(ClaudeBoxLook(box: .empty, at: Clock.at(9)))
    XCTAssertTrue(later.isPlanModeWait)
  }

  /// ⟲ Mutants: the wait not kept by pane, and its end not taking it back.
  func testTheHoldsKeepItByPaneUntilItsEnd() {
    let holds = PaneAutomationHolds()
    let (waiting, other) = (UUID(), UUID())
    holds.setPlanModeWait(true, pane: waiting)
    XCTAssertTrue(holds.holds(of: waiting).isPlanModeWait)
    XCTAssertFalse(holds.holds(of: other).isPlanModeWait)
    XCTAssertFalse(holds.holds(of: waiting).isRotationHold, "it is no rotation hold")
    holds.setPlanModeWait(false, pane: waiting)
    XCTAssertFalse(holds.holds(of: waiting).isPlanModeWait)
  }
}
