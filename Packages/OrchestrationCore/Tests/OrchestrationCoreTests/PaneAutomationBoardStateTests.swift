import Foundation
@testable import OrchestrationCore
import XCTest

/// The banner board services publish into (core-three advisory 11, A18a) and the waiting-alert rule
/// for automation turns (PF11).
final class PaneAutomationBoardStateTests: XCTestCase {
  private let pane = UUID()
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func banner(_ source: PaneAutomationSource, _ text: String, expiresAt: Date? = nil) -> PaneAutomationBanner {
    PaneAutomationBanner(source: source, text: text, detail: PaneAutomationBannerDetail(kind(of: source)), expiresAt: expiresAt)
  }

  private func kind(of source: PaneAutomationSource) -> PaneAutomationBannerKind {
    switch source {
    case .inputLock: .inputLock
    case .limit: .lastTurnFailed
    case .pausedVersion: .relaunchToUseVersion
    case .rotation: .rotation(.awaitingPause, reason: nil)
    case .messages: .messageLoop
    }
  }

  /// ⟲ One rule for every cell: limit > paused version > rotation > messages (F1 #3).
  func testTheCellShowsTheHighestPriorityBanner() {
    var board = PaneAutomationBoardState()
    board.publish(banner(.messages, "10 message turns in a row"), pane: pane)
    board.publish(banner(.rotation, "Context 72%"), pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: now)?.source, .rotation)
    board.publish(banner(.pausedVersion, "Automation paused"), pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: now)?.source, .pausedVersion)
    board.publish(banner(.limit, "Claude 5-hour limit reached"), pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: now)?.source, .limit)
    XCTAssertEqual(board.banners(for: pane, at: now).map(\.source), [.limit, .pausedVersion, .rotation, .messages])
  }

  func testASourceReplacesItsOwnBannerAndClearsOnlyItsOwn() {
    var board = PaneAutomationBoardState()
    board.publish(banner(.rotation, "Rotating when the agent pauses."), pane: pane)
    board.publish(banner(.rotation, "Writing a handoff…"), pane: pane)
    board.publish(banner(.messages, "Waiting"), pane: pane)
    XCTAssertEqual(board.banners(for: pane, at: now).map(\.text), ["Writing a handoff…", "Waiting"])
    board.clear(.rotation, pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: now)?.text, "Waiting")
    board.clearAll(pane: pane)
    XCTAssertNil(board.primary(for: pane, at: now))
    XCTAssertEqual(board, PaneAutomationBoardState())
  }

  func testAnExpiredBannerNoLongerShows() {
    var board = PaneAutomationBoardState()
    board.publish(banner(.rotation, "Rotated.", expiresAt: now.addingTimeInterval(10)), pane: pane)
    board.publish(banner(.messages, "Waiting"), pane: pane)
    XCTAssertEqual(board.primary(for: pane, at: now)?.text, "Rotated.")
    XCTAssertEqual(board.primary(for: pane, at: now.addingTimeInterval(10))?.text, "Waiting")
  }

  /// ⟲ (F1) Badges: one per source, replaced by the source's next, shown in source order; a pane that
  /// closes loses its badges with its banners, and clearing a banner leaves the badges.
  func testBadgesAreOnePerSourceAndGoWithThePane() {
    var board = PaneAutomationBoardState()
    board.publishBadge(PaneAutomationBadge(source: .messages, text: "✉ 1", help: "1 message waits"), pane: pane)
    board.publishBadge(PaneAutomationBadge(source: .messages, text: "✉ 2", help: "2 messages wait"), pane: pane)
    board.publishBadge(PaneAutomationBadge(source: .rotation, text: "Rotation held", help: "Not Now"), pane: pane)
    XCTAssertEqual(board.badges(for: pane).map(\.text), ["Rotation held", "✉ 2"])
    XCTAssertEqual(board.badges(for: pane).last?.accessibilityLabel, "2 messages wait")
    board.publish(banner(.rotation, "Rotated."), pane: pane)
    board.clear(.rotation, pane: pane)
    XCTAssertEqual(board.badges(for: pane).count, 2, "clearing a banner leaves the badges")
    board.clearBadge(.rotation, pane: pane)
    XCTAssertEqual(board.badges(for: pane).map(\.text), ["✉ 2"])
    XCTAssertEqual(board.badges(for: UUID()), [])
    board.clearAll(pane: pane)
    XCTAssertEqual(board.badges(for: pane), [])
    XCTAssertEqual(board, PaneAutomationBoardState())
  }

  func testPanesHaveTheirOwnSlots() {
    var board = PaneAutomationBoardState()
    let other = UUID()
    board.publish(banner(.limit, "limit"), pane: other)
    XCTAssertNil(board.primary(for: pane, at: now))
    XCTAssertEqual(board.primary(for: other, at: now)?.text, "limit")
  }

  // MARK: PF11

  /// ⟲ A rotation turn raises no waiting alert; a message turn alerts as today, and so does Chase's own.
  func testOnlyRotationTurnsSkipTheWaitingAlert() {
    XCTAssertFalse(AutomationTurnRule.raisesWaitingAlert(.rotation))
    XCTAssertTrue(AutomationTurnRule.raisesWaitingAlert(.message))
    XCTAssertTrue(AutomationTurnRule.raisesWaitingAlert(.owner))
    let rotating = UUID()
    let messaged = UUID()
    var ledger = AutomationTurnLedger()
    ledger.record(.rotation, pane: rotating)
    ledger.record(.message, pane: messaged)
    ledger.record(.owner, pane: pane)
    XCTAssertEqual(ledger.quietTurnEnds, [rotating])
    XCTAssertNil(ledger.current[pane], "Chase's own turn leaves no origin")
  }

  /// ⟲ (review-i1a MED-7) Only the end of a rotation turn is skipped, once: a permission prompt or an
  /// elicitation during it, Chase's own turn, or the skipped end itself each end the quiet.
  func testARotationTurnIsQuietOnlyUntilItsEndOrAWaitOnChase() {
    for end in ["waitsOnOwner", "turnEndQuieted", "owner", "forget"] {
      var ledger = AutomationTurnLedger()
      ledger.record(.rotation, pane: pane)
      XCTAssertEqual(ledger.quietTurnEnds, [pane])
      switch end {
      case "waitsOnOwner": ledger.waitsOnOwner(pane: pane)
      case "turnEndQuieted": ledger.turnEndQuieted(pane: pane)
      case "owner": ledger.record(.owner, pane: pane)
      default: ledger.forget(pane: pane)
      }
      XCTAssertEqual(ledger.quietTurnEnds, [], end)
    }
  }
}
