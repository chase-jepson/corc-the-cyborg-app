import Foundation
import XCTest

@testable import SessionPaneCore

/// A pane has ONE terminal view, and a view can be in one place only. Launching from the Agents sheet
/// showed a blank terminal (QA 2026-09-30): the grid behind the sheet picked up the new pane on its
/// next 1 s refresh and moved the view into its own cell. The sheet now holds the pane's terminal
/// while it shows it.
@MainActor
final class TerminalHoldsTests: XCTestCase {
  private final class Host {}

  private let pane = UUID()
  private let sheet = Host()
  private let gridCell = Host()

  func testAPaneNobodyHoldsShowsWherever() {
    let holds = TerminalHolds<Host>()
    XCTAssertTrue(holds.mayShow(pane, in: gridCell))
    XCTAssertTrue(holds.mayShow(pane, in: sheet))
  }

  func testOnlyTheHolderShowsAHeldPane() {
    let holds = TerminalHolds<Host>()
    holds.hold(pane, for: sheet)
    XCTAssertTrue(holds.mayShow(pane, in: sheet))
    XCTAssertFalse(holds.mayShow(pane, in: gridCell))
    XCTAssertTrue(holds.mayShow(UUID(), in: gridCell), "other panes are not held")
  }

  /// The sheet closes: the grid takes the terminal back on its next refresh.
  func testReleasingLetsTheGridShowItAgain() {
    let holds = TerminalHolds<Host>()
    holds.hold(pane, for: sheet)
    holds.releaseAll(from: gridCell)
    XCTAssertFalse(holds.mayShow(pane, in: gridCell), "only the holder can let go")
    holds.releaseAll(from: sheet)
    XCTAssertTrue(holds.mayShow(pane, in: gridCell))
  }

  /// The sheet launched a second agent: the first one's cell may show its terminal again.
  func testHoldingAnotherPaneLetsTheFirstGo() {
    let holds = TerminalHolds<Host>()
    let second = UUID()
    holds.hold(pane, for: sheet)
    holds.hold(second, for: sheet)
    XCTAssertTrue(holds.mayShow(pane, in: gridCell))
    XCTAssertFalse(holds.mayShow(second, in: gridCell))
  }

  /// A holder that is gone (its view torn down without a release) holds nothing.
  func testAHolderThatIsGoneHoldsNothing() {
    let holds = TerminalHolds<Host>()
    var gone: Host? = Host()
    holds.hold(pane, for: gone!)
    gone = nil
    XCTAssertTrue(holds.mayShow(pane, in: gridCell))
  }
}
