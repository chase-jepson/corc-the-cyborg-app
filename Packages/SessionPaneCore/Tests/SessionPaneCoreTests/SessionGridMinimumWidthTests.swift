import XCTest

@testable import SessionPaneCore

/// The grid's minimum width follows its columns, as its minimum height follows its rows: below it the
/// grid scrolls sideways rather than squeeze a terminal under the smallest usable pane (a larger font
/// in Settings ▸ Terminal raises the cell minimum).
final class SessionGridMinimumWidthTests: XCTestCase {
  func testNoPanesNeedNoWidth() {
    XCTAssertEqual(SessionGridLayout.minimumWidth(count: 0, cellMinimumWidth: 80, spacing: 1), 0)
  }

  /// Columns of minimum-width cells, spacing between them, and the grid's padding left and right.
  func testTwoPanesSideBySideNeedTwoMinimumColumns() {
    XCTAssertEqual(SessionGridLayout.minimumWidth(count: 2, cellMinimumWidth: 80, spacing: 4), 2 * 80 + 4 + 2 * 4)
  }

  /// Five panes are 3 × 2: the short last row keeps three column slots.
  func testFivePanesNeedThreeMinimumColumns() {
    XCTAssertEqual(SessionGridLayout.minimumWidth(count: 5, cellMinimumWidth: 80, spacing: 4), 3 * 80 + 2 * 4 + 2 * 4)
  }

  func testTheGridScrollsAlongEachAxisShorterThanItsMinimum() {
    func scrolls(_ width: Double, _ height: Double) -> [Bool] {
      let axes = SessionGridLayout.scrolls(width: width, height: height, minimumWidth: 300, minimumHeight: 200)
      return [axes.horizontally, axes.vertically]
    }
    XCTAssertEqual(scrolls(300, 200), [false, false], "exactly the minimum fits")
    XCTAssertEqual(scrolls(299, 200), [true, false])
    XCTAssertEqual(scrolls(300, 199), [false, true])
    XCTAssertEqual(scrolls(100, 100), [true, true])
  }
}
