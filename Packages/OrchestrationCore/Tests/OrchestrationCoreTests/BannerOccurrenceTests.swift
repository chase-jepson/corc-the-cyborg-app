import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Step 6 A0: each (pane, source) slot counts its showings. A banner ask's identity is (pane, source, occurrence),
/// so Corc's bubble can tell the same ask re-worded from a new one: a Later on an old showing never hides a new
/// one, and an answer to an old one never runs on a new one.
final class BannerOccurrenceTests: XCTestCase {
  private let pane = UUID()
  private let now = BannerCatalog.t0

  private func rotation(_ status: RotationStatus, percent: Int? = 72) throws -> PaneAutomationBanner {
    try XCTUnwrap(RotationBanners.display(status, facts: BannerCatalog.facts(percent: percent), time: BannerCatalog.clock).banner)
  }

  private func occurrence(_ board: PaneAutomationBoardState, _ source: PaneAutomationSource = .rotation) -> Int? {
    board.entries(for: pane, at: now).first { $0.banner.source == source }?.occurrence
  }

  /// ⟲ A re-publish that only moves the numbers — the percent, the notice's end, the loop guard's count — is the
  /// same showing.
  func testARePublishWithNewNumbersKeepsTheOccurrence() throws {
    var board = PaneAutomationBoardState()
    let due = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: now.addingTimeInterval(120)))
    board.publish(try rotation(due, percent: 72), pane: pane)
    let first = try XCTUnwrap(occurrence(board))

    board.publish(try rotation(due, percent: 73), pane: pane)
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context), percent: 74), pane: pane)
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context), percent: 74), pane: pane)

    XCTAssertEqual(board.primary(for: pane, at: now)?.text.hasPrefix("Context 74%"), true)
    XCTAssertEqual(occurrence(board), first)
  }

  /// ⟲ A banner cleared and posted again is a new showing, the same kind and words included: the owner may have
  /// answered the first.
  func testAClearAndAPublishTakeTheNextOccurrence() throws {
    var board = PaneAutomationBoardState()
    let banner = try rotation(RotationStatus(phase: .pending, reason: .context))
    board.publish(banner, pane: pane)
    let first = try XCTUnwrap(occurrence(board))

    board.clear(.rotation, pane: pane)
    XCTAssertNil(occurrence(board))
    board.publish(banner, pane: pane)

    XCTAssertEqual(occurrence(board), first + 1)
  }

  /// ⟲ A new kind in the slot is a new showing: Rotate Now that asked first is not Rotate Now that rotates at the
  /// next pause, and a budget rotation is not the context's.
  func testANewKindTakesTheNextOccurrence() throws {
    var board = PaneAutomationBoardState()
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context, wait: .askFirst)), pane: pane)
    let first = try XCTUnwrap(occurrence(board))

    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context, isForced: true)), pane: pane)
    XCTAssertEqual(occurrence(board), first + 1, "ask first, then rotating at the next pause")

    board.publish(try rotation(RotationStatus(phase: .pending, reason: .budget, isForced: true)), pane: pane)
    XCTAssertEqual(occurrence(board), first + 2, "the context, then the budget")
  }

  /// Each slot counts its own: another source's or another pane's showings never move this one's.
  func testEachSlotCountsItsOwn() throws {
    var board = PaneAutomationBoardState()
    let other = UUID()
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context)), pane: pane)
    let first = try XCTUnwrap(occurrence(board))
    let loop = PaneAutomationBanner(
      source: .messages, text: MessagingText.messageTurnsInARow(10),
      detail: PaneAutomationBannerDetail(.messageLoop, numbers: PaneAutomationBannerNumbers(count: 10)), tone: .warning)

    board.publish(loop, pane: pane)
    board.clear(.messages, pane: pane)
    board.publish(loop, pane: pane)
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .budget)), pane: other)

    XCTAssertEqual(occurrence(board), first)
    XCTAssertEqual(occurrence(board, .messages), 2)
    XCTAssertEqual(board.entries(for: other, at: now).map(\.occurrence), [1])
  }

  /// A pane gone for good takes its counts with it: nothing of it stays on the board.
  func testClearAllForgetsThePanesCounts() throws {
    var board = PaneAutomationBoardState()
    board.publish(try rotation(RotationStatus(phase: .pending, reason: .context)), pane: pane)
    board.clear(.rotation, pane: pane)

    board.clearAll(pane: pane)

    XCTAssertEqual(board, PaneAutomationBoardState())
  }

  /// The board shows each banner with its occurrence, in the cell's order, and an expired one goes from both.
  func testEntriesFollowTheBannersOrderAndExpiry() throws {
    var board = PaneAutomationBoardState()
    let due = try rotation(RotationStatus(phase: .pending, reason: .context))
    let lock = PaneAutomationBanner(
      source: .inputLock, text: "Locked.", detail: PaneAutomationBannerDetail(.inputLock), expiresAt: now.addingTimeInterval(5))
    board.publish(due, pane: pane)
    board.publish(lock, pane: pane)

    XCTAssertEqual(board.entries(for: pane, at: now).map(\.banner), board.banners(for: pane, at: now))
    XCTAssertEqual(board.entries(for: pane, at: now).map(\.banner.source), [.inputLock, .rotation])
    XCTAssertEqual(board.entries(for: pane, at: now.addingTimeInterval(5)).map(\.banner.source), [.rotation])
  }
}
