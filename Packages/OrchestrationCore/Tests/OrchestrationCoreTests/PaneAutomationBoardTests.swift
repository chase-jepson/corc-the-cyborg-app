import Foundation
import Observation
@testable import OrchestrationCore
import XCTest

/// review-f1 B8 — the board is observed by pane: a cell that read its own pane's banner and badges is told
/// of its own pane's changes only, and never of a publish that changed nothing.
@MainActor
final class PaneAutomationBoardTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()

  private final class Tracked: @unchecked Sendable {
    var isChanged = false
  }

  /// What a cell reads of pane `pane`: its one banner and its badges.
  private func cellReading(_ board: PaneAutomationBoard, pane: UUID) -> Tracked {
    let tracked = Tracked()
    withObservationTracking {
      _ = board.primary(for: pane)
      _ = board.badges(for: pane)
    } onChange: {
      tracked.isChanged = true
    }
    return tracked
  }

  private let rotation = PaneAutomationBanner(
    source: .rotation, text: "Context 72%", detail: PaneAutomationBannerDetail(.rotation(.dueAtNextPause, reason: nil)))
  private let message = PaneAutomationBadge(source: .messages, text: "✉ 1", help: "1 message waits")
  private let held = PaneAutomationBadge(source: .rotation, text: "Rotation held", help: "Rotation waits for the agent")

  /// ⟲ A banner, a badge or a clear on pane A tells A's cell, never B's.
  func testAChangeToOnePaneTellsOnlyThatPanesCell() {
    let changes: [(String, (PaneAutomationBoard) -> Void)] = [
      ("publish", { $0.publish(self.rotation, pane: self.a) }),
      ("publish a badge", { $0.publishBadge(self.held, pane: self.a) }),
      ("clear", { $0.clear(.inputLock, pane: self.a) }),
      ("clear a badge", { $0.clearBadge(.messages, pane: self.a) }),
      ("clear all", { $0.clearAll(pane: self.a) }),
    ]
    for (name, change) in changes {
      let board = PaneAutomationBoard()
      board.publish(
        PaneAutomationBanner(source: .inputLock, text: "Input is locked", detail: PaneAutomationBannerDetail(.inputLock)),
        pane: a)
      board.publishBadge(message, pane: a)
      board.publish(rotation, pane: b)
      let cellA = cellReading(board, pane: a)
      let cellB = cellReading(board, pane: b)
      change(board)
      XCTAssertTrue(cellA.isChanged, "\(name): A's cell was not told")
      XCTAssertFalse(cellB.isChanged, "\(name): B's cell was told of A's change")
    }
  }

  /// ⟲ (review-hyg8 M4) Each reader on its own is told of its pane's change: a header that reads only the
  /// badges, a cell that reads only its banner, and a reader of all the banners.
  func testEachReaderAloneIsToldOfItsPanesChange() {
    let readers: [(String, (PaneAutomationBoard) -> Void)] = [
      ("badges", { _ = $0.badges(for: self.a) }),
      ("primary", { _ = $0.primary(for: self.a) }),
      ("banners", { _ = $0.banners(for: self.a) }),
    ]
    for (name, read) in readers {
      let board = PaneAutomationBoard()
      let tracked = Tracked()
      withObservationTracking { read(board) } onChange: { tracked.isChanged = true }
      board.publishBadge(message, pane: a)
      XCTAssertTrue(tracked.isChanged, "a reader of \(name) alone was not told")
    }
  }

  /// ⟲ review-f4 N2: a pane gone for good (`clearAll`) tells every departure observer once its entries
  /// went — a pane with nothing on the board too. No other change does, and a removed observer hears
  /// nothing.
  func testAPaneGoneForGoodTellsTheDepartureObservers() {
    let board = PaneAutomationBoard()
    var gone: [UUID] = []
    var bannerSeen: [PaneAutomationBanner?] = []
    let token = board.addDepartureObserver { pane in
      gone.append(pane)
      bannerSeen.append(board.primary(for: pane))
    }
    board.publish(rotation, pane: a)
    board.publishBadge(message, pane: a)
    board.clear(.rotation, pane: a)
    board.clearBadge(.messages, pane: a)
    XCTAssertEqual(gone, [], "only a pane gone for good is a departure")

    board.publish(rotation, pane: a)
    board.clearAll(pane: a)
    board.clearAll(pane: b)
    XCTAssertEqual(gone, [a, b], "B had nothing on the board and still left")
    XCTAssertEqual(bannerSeen, [nil, nil], "the observer hears after the entries went")

    board.removeDepartureObserver(token)
    board.clearAll(pane: a)
    XCTAssertEqual(gone, [a, b])
  }

  /// A publish or a clear that changes nothing tells no one; the cell still reads what is there.
  func testAChangeThatChangesNothingTellsNoOne() {
    let board = PaneAutomationBoard()
    board.publish(rotation, pane: a)
    let cell = cellReading(board, pane: a)
    board.publish(rotation, pane: a)
    board.clear(.limit, pane: a)
    board.clearBadge(.messages, pane: a)
    XCTAssertFalse(cell.isChanged)
    XCTAssertEqual(board.primary(for: a), rotation)
    XCTAssertEqual(board.state.primary(for: a, at: Date()), rotation)
  }
}
