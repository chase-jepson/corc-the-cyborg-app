import XCTest

@testable import SessionMessaging

/// review-f2 B4: a hold is a phrase that every caller ends with its own period ("1 message waits: …."),
/// so a reason given as a whole sentence loses its own period — no text ends "..".
final class DeliveryHoldTextTests: XCTestCase {
  /// ⟲ A reason in its own words that ends a sentence (a reads-only reason does) drops its period; any
  /// other reason is kept as it is.
  func testAnOtherReasonIsAPhraseWithoutItsPeriod() {
    let sentence = DeliveryHold.other("Automation is off in Codex panes until a short Codex check passes.")
    XCTAssertEqual(sentence.description, "Automation is off in Codex panes until a short Codex check passes")
    XCTAssertEqual(DeliveryHold.other("This session started without automation. ").description, "This session started without automation")
    XCTAssertEqual(DeliveryHold.other("two..").description, "two")
    XCTAssertEqual(DeliveryHold.other("a permission prompt shows").description, "a permission prompt shows")
    XCTAssertEqual(DeliveryHold.other("v2.1.293 is new").description, "v2.1.293 is new")
  }

  /// ⟲ review-anyver F4: a message to a pane whose writes are paused — a change its self-check found, a version
  /// CommandOS can't read — waits in words that fit each: the pause is the session's, never only its version's.
  func testAPausedSessionsWordsNameTheSession() {
    XCTAssertEqual(DeliveryHold.automationPaused.description, "automation is paused in this session")
  }

  /// No hold's own text ends with a period.
  func testNoHoldEndsWithAPeriod() {
    let holds: [DeliveryHold] = [
      .agentWorking, .userTyping, .rotationInProgress, .usageLimit, .contextFull, .lastTurnFailed, .automationPaused,
      .inputUnconfirmed, .notRunning, .waitingForFirstTurn, .messageTurnsInARow(10), .other("Paused: 2.1.300."),
    ]
    for hold in holds {
      XCTAssertFalse(hold.description.hasSuffix("."), hold.description)
    }
  }
}
