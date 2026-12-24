import XCTest

@testable import SessionPaneCore

final class GridWheelRoutingTests: XCTestCase {
  func testAFreshShellInAScrollingGridHandsTheWheelToTheGrid() {
    XCTAssertTrue(
      GridWheelRouting.forwardsToGrid(
        isGridScrolling: true, reportsMouse: false, isAlternateScreen: false, canScrollBack: false))
  }

  func testTheTerminalKeepsTheWheelWheneverItHasAUseForIt() {
    for (reportsMouse, isAlternateScreen, canScrollBack) in [(true, false, false), (false, true, false), (false, false, true)] {
      XCTAssertFalse(
        GridWheelRouting.forwardsToGrid(
          isGridScrolling: true, reportsMouse: reportsMouse, isAlternateScreen: isAlternateScreen,
          canScrollBack: canScrollBack))
    }
  }

  func testAGridThatFitsNeverTakesTheWheel() {
    XCTAssertFalse(
      GridWheelRouting.forwardsToGrid(
        isGridScrolling: false, reportsMouse: false, isAlternateScreen: false, canScrollBack: false))
  }
}
