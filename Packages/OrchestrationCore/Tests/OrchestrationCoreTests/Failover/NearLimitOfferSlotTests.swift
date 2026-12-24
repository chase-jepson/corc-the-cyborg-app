import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Review-f4 B8: the `.limit` slot's owner rule. F4's limit watch owns it; F5's near-limit offer is a
/// guest that never replaces another banner, never takes the slot back, and clears only itself.
final class NearLimitOfferSlotTests: XCTestCase {
  private let pane = UUID()
  private let now = FailoverFixtures.now
  private let offer = PaneAutomationBanner(
    source: .limit, text: "Claude is near its 5-hour limit.",
    detail: PaneAutomationBannerDetail(.nearLimit(account: "Claude", window: .fiveHour, handOffTo: "Codex")), tone: .warning,
    buttons: [AutomationBannerButton("Hand Off to Codex Now", action: .handOffNow), AutomationBannerButton("Not Now", action: .dismiss)])
  private let failed = PaneAutomationBanner(
    source: .limit, text: "The last turn ended with an error.", detail: PaneAutomationBannerDetail(.lastTurnFailed),
    tone: .warning)

  private func apply(_ operation: LimitBannerSlot.Operation, to board: inout PaneAutomationBoardState) {
    switch operation {
    case .none: break
    case .publish(let banner): board.publish(banner, pane: pane)
    case .clear: board.clear(.limit, pane: pane)
    }
  }

  /// ⟲ While F4's banner holds the slot the offer stays out, so F4 never reads its own banner as dismissed
  /// (its `LimitBannerSlot` treats another publisher as a dismissal).
  func testTheOfferNeverReplacesTheLimitWatchsBanner() {
    var board = PaneAutomationBoardState()
    var watch = LimitBannerSlot()
    apply(watch.applying(.show(failed)), to: &board)
    var offers = NearLimitOfferSlot()

    let operation = offers.offering(offer, board: board, pane: pane, at: now)
    apply(operation, to: &board)

    XCTAssertEqual(operation, .none, "the caller records the window only when the offer shows")
    XCTAssertEqual(board.primary(for: pane, at: now), failed)
    XCTAssertFalse(watch.noteBoard(board, pane: pane, at: now), "F4's banner was not dismissed")
    XCTAssertNil(offers.shown)
  }

  /// ⟲ F4's banner — its no-button `lastTurnFailed` too — replaces a showing offer and wins. The offer sees
  /// itself gone, and its withdraw never clears F4's banner.
  func testTheLimitWatchsBannerReplacesTheOfferAndTheOfferNeverClearsIt() {
    var board = PaneAutomationBoardState()
    var offers = NearLimitOfferSlot()
    apply(offers.offering(offer, board: board, pane: pane, at: now), to: &board)
    XCTAssertEqual(board.primary(for: pane, at: now), offer)

    var watch = LimitBannerSlot()
    apply(watch.applying(.show(failed)), to: &board)
    var unlooked = offers
    apply(unlooked.withdrawing(board: board, pane: pane, at: now), to: &board)
    XCTAssertEqual(board.primary(for: pane, at: now), failed, "the offer clears only itself, looked at or not")
    XCTAssertTrue(offers.noteBoard(board, pane: pane, at: now), "the offer is gone")
    XCTAssertFalse(watch.noteBoard(board, pane: pane, at: now))

    apply(offers.withdrawing(board: board, pane: pane, at: now), to: &board)
    XCTAssertEqual(board.primary(for: pane, at: now), failed)
    XCTAssertEqual(offers.offering(offer, board: board, pane: pane, at: now), .none, "and never takes the slot back")
  }

  func testTheOfferShowsInAnEmptySlotUpdatesItselfAndClearsOnlyItself() {
    var board = PaneAutomationBoardState()
    var offers = NearLimitOfferSlot()
    apply(offers.offering(offer, board: board, pane: pane, at: now), to: &board)
    XCTAssertEqual(offers.offering(offer, board: board, pane: pane, at: now), .none, "already shown")
    let noted = PaneAutomationBanner(
      source: .limit, text: offer.text + " Note.", detail: offer.detail, tone: .warning, buttons: offer.buttons)
    XCTAssertEqual(offers.offering(noted, board: board, pane: pane, at: now), .publish(noted))
    apply(.publish(noted), to: &board)
    XCTAssertEqual(offers.withdrawing(board: board, pane: pane, at: now), .clear)

    // Not Now: the grid's Dismiss took the offer down. The slot sees it gone and clears nothing.
    var dismissed = NearLimitOfferSlot()
    var other = PaneAutomationBoardState()
    apply(dismissed.offering(offer, board: other, pane: pane, at: now), to: &other)
    other.clear(.limit, pane: pane)
    XCTAssertTrue(dismissed.noteBoard(other, pane: pane, at: now))
    XCTAssertEqual(dismissed.withdrawing(board: other, pane: pane, at: now), .none)
  }

  /// The offer's words and buttons (§6): Hand Off to Codex Now · Not Now, and Not Now only dismisses.
  func testTheOfferBanner() {
    let target = FailoverTarget(subscription: .codexPersonal, name: "Codex", model: "gpt-6-sol", reason: "")
    let evaluation = PreemptiveHandoffRule(mode: .offer).evaluate(
      session: .claudePersonal, sessionModel: "opus", quota: FailoverFixtures.quota(.claudePersonal, fiveHour: 0.91),
      isUsageOn: true, isLimitBlocked: false, target: FailoverTargetChoice(target: target, assessments: []),
      automaticMove: .allowed, accounts: [.claudePersonal, .codexPersonal], history: PreemptiveHistory(), now: now)
    guard case .offer(let offer) = evaluation.verdict else { return XCTFail("\(evaluation.verdict)") }
    let banner = FailoverText.nearLimitBanner(offer)
    XCTAssertEqual(banner.text, "Claude is near its 5-hour limit.")
    XCTAssertEqual(banner.source, .limit)
    XCTAssertEqual(banner.buttons.map(\.title), ["Hand Off to Codex Now", "Not Now"])
    XCTAssertEqual(banner.buttons.map(\.action), [.handOffNow, .dismiss])
  }

  // MARK: The identity banner (I12)

  /// ⟲ After a move to another account the Done banner names the change, and stays longer than Done.
  func testTheDoneBannerOfAMoveToAnotherAccountNamesTheChange() throws {
    let identity = "Now on Codex · was claude·personal·opus 2 · reason: Claude 5-hour limit."
    let facts = RotationBannerFacts(percent: nil, mode: .automatic, rotatedAt: now, hasHandoff: true, identity: identity)
    let banner = try XCTUnwrap(RotationBanners.display(RotationStatus(phase: .rotated), facts: facts, time: { _ in "" }).banner)
    XCTAssertEqual(banner.text, identity)
    XCTAssertEqual(banner.source, .rotation)
    XCTAssertEqual(banner.expiresAt, now.addingTimeInterval(RotationBanners.identityShows))
    XCTAssertEqual(banner.buttons.map(\.action), [.showHandoff])

    let plain = RotationBanners.display(
      RotationStatus(phase: .rotated), facts: RotationBannerFacts(percent: nil, mode: .automatic, rotatedAt: now),
      time: { _ in "" }).banner
    XCTAssertEqual(plain?.text, "Rotated. The fresh session confirmed the handoff.")
    XCTAssertEqual(plain?.expiresAt, now.addingTimeInterval(RotationBanners.doneShows))
  }
}
