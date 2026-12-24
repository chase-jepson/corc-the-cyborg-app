import Foundation
@testable import OrchestrationCore
import XCTest

/// Step 6 U2 — the board tells its change observers of every change, so Corc's asks sweep their notices on every
/// board publish or clear (CorcAsksCore README, contract step 5), and of nothing that changed nothing.
@MainActor
final class PaneAutomationBoardChangeObserverTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()
  private let rotation = PaneAutomationBanner(
    source: .rotation, text: "Context 72%", detail: PaneAutomationBannerDetail(.rotation(.dueAtNextPause, reason: nil)))
  private let held = PaneAutomationBadge(source: .rotation, text: "Rotation held", help: "Rotation waits for the agent")

  private final class Heard {
    var panes: [UUID] = []
  }

  private func observed(_ board: PaneAutomationBoard) -> Heard {
    let heard = Heard()
    _ = board.addChangeObserver { heard.panes.append($0) }
    return heard
  }

  /// ⟲ Each kind of change tells the observer once, with its pane, after the change is on the board.
  func testEveryChangeTellsTheObserverOnceWithItsPane() {
    let board = PaneAutomationBoard()
    var seen: [Int] = []
    _ = board.addChangeObserver { _ in seen.append(board.state.entries(for: self.a, at: .distantPast).count) }
    let heard = observed(board)
    board.publish(rotation, pane: a)
    board.publishBadge(held, pane: b)
    board.clearBadge(.rotation, pane: b)
    board.clear(.rotation, pane: a)
    board.publish(rotation, pane: a)
    board.clearAll(pane: a)
    XCTAssertEqual(heard.panes, [a, b, b, a, a, a])
    XCTAssertEqual(seen, [1, 1, 1, 0, 1, 0], "told after the change, never before")
  }

  /// ⟲ A publish or clear that changes nothing tells no one.
  func testAChangeThatChangesNothingTellsNoOne() {
    let board = PaneAutomationBoard()
    board.publish(rotation, pane: a)
    let heard = observed(board)
    board.publish(rotation, pane: a)
    board.clear(.limit, pane: a)
    board.clearBadge(.messages, pane: b)
    XCTAssertEqual(heard.panes, [])
  }

  func testARemovedObserverHearsNothing() {
    let board = PaneAutomationBoard()
    var count = 0
    let token = board.addChangeObserver { _ in count += 1 }
    board.publish(rotation, pane: a)
    board.removeChangeObserver(token)
    board.clear(.rotation, pane: a)
    XCTAssertEqual(count, 1)
  }
}
