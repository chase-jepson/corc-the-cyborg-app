import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// review-i9b LOW-A: a rewait (the hit's window is filled from a usage reading) must not restart the pane wait. The "continue" is due,
/// the pane is busy from the first look, and the wait for a free pane counts from that first look to its own limit.
final class LimitRewaitPaneWaitTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private let busy = LimitContinueHold.pane(why: "a key is held.")
  private let gaveUp = "Corc stopped waiting to type “continue”. Continue by hand."

  /// A Codex pane that hit a 5-hour limit with an unknown window, then a first busy look at the due time. `flip`: a usage reading
  /// at due + 545 s changes the hit's window, which rewaits for the same reset. The pane frees at due + 910 s.
  /// After the hit every drain brings a new jitter unit, as the App's does (`LimitWatchService` draws one each drain): only
  /// the unit the wait started with may set its due time (review-i9c P12).
  private func rewaitAfterFirstLook(flip: Bool) -> (pane: Harness, due: Date) {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.ranOneTurn()
    pane.continueHold = busy
    pane.advance(to: Harness.hitAt)
    pane.usageReads(fiveHour: 1.0, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.hitsTheLimit(window: .unknown, resetsAt: Harness.resetAt)
    pane.jitterUnit = 0.9
    let due = Harness.resetAt.addingTimeInterval(60)
    pane.tick(at: due)
    pane.tick(at: due.addingTimeInterval(540))
    if flip {
      pane.usageReads(fiveHour: 0.1, weekly: 0.5, fiveHourResets: Harness.resetAt.addingTimeInterval(5 * 3_600))
    }
    pane.tick(at: due.addingTimeInterval(545))
    return (pane, due)
  }

  private func finish(_ pane: Harness, due: Date) {
    pane.tick(at: due.addingTimeInterval(600))
    pane.tick(at: due.addingTimeInterval(900))
    pane.continueHold = nil
    pane.tick(at: due.addingTimeInterval(910))
  }

  /// No rewait: the wait gives up at ten minutes and nothing is typed when the pane frees. Pins the baseline the rewait must match.
  func testWithoutARewaitThePaneWaitEndsAtTenMinutes() {
    let (pane, due) = rewaitAfterFirstLook(flip: false)
    pane.tick(at: due.addingTimeInterval(600))
    XCTAssertTrue(pane.banner?.text.hasSuffix(gaveUp) ?? false, pane.banner?.text ?? "")
    finish(pane, due: due)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// review-i9c P11b: Ask me holds typing on its own (`isTypingHeld`); it never takes the wait's owner. So a rewait while Ask me is on
  /// keeps the typed owner, and back on Wait and resume with the pane free the "continue" is typed once, as with no rewait (LOW-2).
  func testARewaitUnderAskMeKeepsTheTypedOwnerSoWaitTypesOnceAfter() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.ranOneTurn()
    pane.continueHold = busy
    pane.advance(to: Harness.hitAt)
    pane.usageReads(fiveHour: 1.0, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.hitsTheLimit(window: .unknown, resetsAt: Harness.resetAt)
    let due = Harness.resetAt.addingTimeInterval(60)
    pane.tick(at: due.addingTimeInterval(10))
    XCTAssertEqual(pane.watch.hit?.window, .fiveHour, "the first reading filled the window")
    pane.policy = .ask
    pane.usageReads(fiveHour: 0.1, weekly: 0.5, fiveHourResets: Harness.resetAt.addingTimeInterval(5 * 3_600))
    pane.tick(at: due.addingTimeInterval(20))
    XCTAssertEqual(pane.watch.hit?.window, .unknown, "the second reading rewaited under Ask me")
    XCTAssertEqual(pane.watch.schedule.pending?.owner, .typedContinue, "Ask me holds the typing, not the owner")
    pane.ticks(for: 1_200)
    XCTAssertEqual(pane.typedContinues, 0, "nothing is typed under Ask me")
    XCTAssertTrue(pane.watch.schedule.resumed.isEmpty, "Ask me spends no reset key")
    pane.policy = .waitAndResume
    pane.continueHold = nil
    pane.ticks(for: 60)
    XCTAssertEqual(pane.typedContinues, 1)
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 1, "once per reset")
  }

  /// The other side of P11b: a rewait under Ask me makes no typed owner either. A wait that began under Ask me stays the owner's, as with no rewait.
  func testARewaitUnderAskMeMakesNoTypedOwnerOfAWaitThatBeganUnderIt() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.policy = .ask
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.usageReads(fiveHour: 1.0, weekly: 0.5, fiveHourResets: Harness.resetAt)
    pane.hitsTheLimit(window: .unknown, resetsAt: Harness.resetAt)
    let due = Harness.resetAt.addingTimeInterval(60)
    pane.tick(at: due.addingTimeInterval(10))
    XCTAssertEqual(pane.watch.schedule.pending?.owner, .owner, "a wait that begins under Ask me is the owner's")
    pane.usageReads(fiveHour: 0.1, weekly: 0.5, fiveHourResets: Harness.resetAt.addingTimeInterval(5 * 3_600))
    pane.tick(at: due.addingTimeInterval(20))
    XCTAssertEqual(pane.watch.hit?.window, .unknown, "the second reading rewaited under Ask me")
    XCTAssertEqual(pane.watch.schedule.pending?.owner, .owner)
    pane.policy = .waitAndResume
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// A rewait at due + 545 s keeps the first look: at due + 600 s the pane says it stopped waiting, and nothing is typed at due + 910 s.
  func testARewaitMidWaitDoesNotRestartThePaneWait() {
    let (pane, due) = rewaitAfterFirstLook(flip: true)
    XCTAssertEqual(pane.watch.hit?.window, .unknown, "the usage reading changed the hit")
    XCTAssertEqual(pane.watch.schedule.pending?.continueDue, due, "the rewait keeps the stored jitter, not this drain's")
    XCTAssertEqual(pane.watch.schedule.pending?.firstDueLook, due, "the first busy look carried over")
    pane.tick(at: due.addingTimeInterval(600))
    XCTAssertTrue(pane.banner?.text.hasSuffix(gaveUp) ?? false, pane.banner?.text ?? "")
    finish(pane, due: due)
    XCTAssertEqual(pane.typedContinues, 0)
  }
}
