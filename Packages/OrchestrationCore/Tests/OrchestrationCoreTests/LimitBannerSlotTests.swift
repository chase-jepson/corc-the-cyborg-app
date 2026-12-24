import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4, review-f4: the limit watch's hold on a pane's shared `.limit` slot — it publishes its
/// own banner, sees Do Nothing (the grid clears the slot) or another service's banner take the slot,
/// and never clears a banner it did not publish.
final class LimitBannerSlotTests: XCTestCase {
  private let pane = UUID()
  private let now = Date(timeIntervalSince1970: 1_791_493_500)
  private let mine = PaneAutomationBanner(
    source: .limit, text: "Claude 5-hour limit reached.",
    detail: PaneAutomationBannerDetail(.limit(account: "Claude", window: .fiveHour, next: .resetUnknown, handOffTo: nil)),
    tone: .warning)
  private let other = PaneAutomationBanner(
    source: .limit, text: "Claude is near its 5-hour limit.",
    detail: PaneAutomationBannerDetail(.nearLimit(account: "Claude", window: .fiveHour, handOffTo: "Codex")), tone: .info)

  /// Applies `operation` to `board` as the App does.
  private func apply(_ operation: LimitBannerSlot.Operation, to board: inout PaneAutomationBoardState) {
    switch operation {
    case .none: break
    case .publish(let banner): board.publish(banner, pane: pane)
    case .clear: board.clear(.limit, pane: pane)
    }
  }

  /// A banner is published once; the same one again is nothing; a clear clears it.
  func testItPublishesOnceAndClearsWhatItPublished() {
    var slot = LimitBannerSlot()
    XCTAssertEqual(slot.applying(.show(mine)), .publish(mine))
    XCTAssertEqual(slot.applying(.show(mine)), .none)
    XCTAssertEqual(slot.applying(.unchanged), .none)
    XCTAssertEqual(slot.applying(.clear), .clear)
    XCTAssertEqual(slot.applying(.clear), .none)
  }

  /// ⟲ Do Nothing cleared the slot: the slot sees its banner gone and never clears the slot later.
  func testADismissedBannerIsSeenAndNeverClearedAgain() {
    var board = PaneAutomationBoardState()
    var slot = LimitBannerSlot()
    apply(slot.applying(.show(mine)), to: &board)
    XCTAssertFalse(slot.noteBoard(board, pane: pane, at: now))
    board.clear(.limit, pane: pane)
    XCTAssertTrue(slot.noteBoard(board, pane: pane, at: now))
    XCTAssertFalse(slot.noteBoard(board, pane: pane, at: now), "seen once")
    XCTAssertEqual(slot.applying(.clear), .none)
  }

  /// ⟲ Another service's banner took the slot (F5's offer): the watch never clears it, and its own next
  /// banner — a new limit — is published again.
  func testItNeverClearsABannerItDidNotPublish() {
    var board = PaneAutomationBoardState()
    var slot = LimitBannerSlot()
    apply(slot.applying(.show(mine)), to: &board)
    board.publish(other, pane: pane)
    XCTAssertTrue(slot.noteBoard(board, pane: pane, at: now))
    apply(slot.applying(.clear), to: &board)
    XCTAssertEqual(board.primary(for: pane, at: now), other)
    XCTAssertEqual(slot.applying(.show(mine)), .publish(mine))
  }
}
