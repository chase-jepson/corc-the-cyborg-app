import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4, review-f4 part 2: a clean turn end as a resume (B12), a late report of a limit that
/// is over (M14), who asks for usage after a wake (B2), and Do Nothing (the owner's dismissal).
final class LimitWatchBacklogTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private static let should = "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM."
  private static let stale = "Claude didn't continue on its own — check the pane and choose there."

  private func limited(_ subscription: Subscription = .claudePersonal, _ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(subscription)
    configure(pane)
    pane.ranOneTurn()
    if subscription.provider == .codex {
      pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    } else {
      pane.hitsTheLimit()
    }
    return pane
  }

  // MARK: B12 — a clean turn end resumes

  /// ⟲ A Claude turn that ends cleanly after the limit is a resume: one "continued" notification naming
  /// the time, and the banner goes with the block.
  func testACleanTurnEndAfterTheLimitIsAContinue() {
    let pane = limited()
    pane.tick(at: Harness.resetAt.addingTimeInterval(60))
    pane.send(.turnEnded(TurnEnd(promptID: "p2")))
    XCTAssertNil(pane.banner)
    XCTAssertEqual(
      pane.notices.filter { $0.kind == .continued }.map(\.body), ["claude·personal·opus 2 continued at 3:11 PM."])
    pane.ticks(for: 10 * 60)
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }.count, 1)
  }

  /// A Codex turn that ends cleanly after the limit is the owner's: no "continued".
  func testACodexCleanTurnEndIsTheOwners() {
    let pane = limited(.codexPersonal)
    pane.advance(by: 60)
    pane.send(.turnEnded(TurnEnd()))
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }, [])
  }

  // MARK: M14 — a late report of a limit that is over

  /// ⟲ A report stamped before the last clean turn end, read late while a new limit is waited on, is
  /// about the limit that is over: it fills in nothing.
  func testALateReportOfAnEndedLimitFillsNothing() {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(pane.banner?.text, "Claude usage limit reached. Resets: unknown.")
    let old = UsageLimitHit(
      subscription: .claudePersonal, window: .weekly, resetsAt: Harness.weeklyResetAt,
      observedAt: Harness.hitAt.addingTimeInterval(-120))
    pane.send(.limitReported(old), at: Harness.hitAt.addingTimeInterval(-120))
    XCTAssertEqual(pane.banner?.text, "Claude usage limit reached. Resets: unknown.")
  }

  // MARK: B2 — only a typed "continue" asks for usage after a wake

  /// ⟲ After a wake only a wait that would type "continue" asks for a usage reading: not a Claude pane,
  /// not a Codex pane whose owner resumes.
  func testOnlyATypedContinueWaitAsksForAReadingAfterAWake() {
    for (subscription, isTyping, expected) in [
      (Subscription.claudePersonal, true, 0), (.codexPersonal, false, 0), (.codexPersonal, true, 1),
    ] {
      let pane = limited(subscription) {
        $0.codexWritesEnabled = isTyping
        $0.isUsageOn = true
      }
      pane.tick(at: Harness.hitAt.addingTimeInterval(60))
      pane.sleep(for: 3_600)
      pane.tick(at: pane.now)
      pane.ticks(for: 60)
      XCTAssertEqual(pane.usageRefreshes, expected, "\(subscription) typing \(isTyping)")
    }
  }

  // MARK: Do Nothing

  /// ⟲ A dismissed banner stays dismissed when only its buttons would change — a Hand Off target with
  /// room appears — or time passes before the stale path.
  func testADismissedBannerStaysDismissedAcrossAButtonChange() {
    let pane = limited()
    XCTAssertEqual(pane.banner?.text, Self.should)
    pane.dismiss()
    pane.isUsageOn = true
    pane.target = Harness.codexTarget
    pane.tick(at: Harness.hitAt.addingTimeInterval(30))
    XCTAssertNil(pane.banner)
    pane.tick(at: Harness.resetAt.addingTimeInterval(299))
    XCTAssertNil(pane.banner)
  }

  /// ⟲ The stale path brings a dismissed banner back: it asks the owner to choose in the pane. Dismissed
  /// again, it stays down.
  func testTheStalePathBringsADismissedBannerBack() {
    let pane = limited()
    pane.dismiss()
    pane.tick(at: Harness.resetAt.addingTimeInterval(300))
    XCTAssertEqual(pane.banner?.text, Self.stale)
    pane.dismiss()
    pane.ticks(for: 10 * 60)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ A new limit after a dismissal shows: the owner's retry failed again.
  func testANewLimitAfterADismissalShows() {
    let pane = limited()
    pane.dismiss()
    pane.advance(to: Harness.hitAt.addingTimeInterval(60))
    pane.send(.promptSubmitted(promptID: "p3", markers: []), ownerProven: true)
    pane.advance(by: 5)
    pane.failsOnTheLimit()
    XCTAssertEqual(pane.banner?.text, Self.should)
  }
}
