import Foundation
import XCTest
@testable import AgentSignalsCore

/// #63: a fresh Codex pane with the owner's draft in its box. The words change (OrchestrationCore's `DraftOverFirstTurnWordsTests`); the decision does not.
final class FreshPaneDraftDecisionTests: XCTestCase {
  private func holds(_ kind: WriteKind, box: ScreenEcho.Before, lookAt: TimeInterval) -> [InjectionHold] {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .recordingUserInput(at: Clock.at(10), isSubmitKey: false, isTextEdit: true)
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: Clock.at(1))
    let context = VerdictContext(
      writeGate: .allowed, terminal: terminal, claudeBox: ClaudeBoxLook(box: box, at: Clock.at(lookAt)), codexScreen: .mainConversation)
    return machine.injectionVerdict(for: kind, now: Clock.at(lookAt + 0.05), context: context).holds
  }

  /// ⟲ A message holds on both the first turn and the draft while the draft stands, and a look at the emptied box answers both together.
  func testAMessageStillHoldsOnTheDraftAndIsAnsweredWhenItClears() {
    let standing = holds(.message, box: .notEmpty, lookAt: 20)
    XCTAssertTrue(standing.contains(.firstTurnPending), "\(standing)")
    XCTAssertTrue(standing.contains(.userTyping), "\(standing)")
    XCTAssertEqual(holds(.message, box: .empty, lookAt: 20), [], "the draft cleared and the empty box settled")
  }

  /// ⟲ Deliver Now never takes the box's answer, and never holds on the draft.
  func testDeliverNowKeepsItsFirstTurnHold() {
    XCTAssertEqual(holds(.deliverNow, box: .notEmpty, lookAt: 20), [.firstTurnPending])
    XCTAssertEqual(holds(.deliverNow, box: .empty, lookAt: 20), [.firstTurnPending])
  }
}
