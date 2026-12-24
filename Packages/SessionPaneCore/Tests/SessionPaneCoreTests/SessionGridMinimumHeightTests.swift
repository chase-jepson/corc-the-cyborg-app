import XCTest

@testable import SessionPaneCore

final class SessionGridMinimumHeightTests: XCTestCase {
  func testNoPanesNeedNoHeight() {
    XCTAssertEqual(SessionGridLayout.minimumHeight(count: 0, cellMinimumHeight: 50, spacing: 4), 0)
  }

  /// Rows of minimum-height cells, spacing between them, and the grid's padding above and below.
  func testNinePanesNeedThreeMinimumRows() {
    XCTAssertEqual(SessionGridLayout.minimumHeight(count: 9, cellMinimumHeight: 50, spacing: 4), 3 * 50 + 2 * 4 + 2 * 4)
  }

  func testTwoPanesSideBySideNeedOneRow() {
    XCTAssertEqual(SessionGridLayout.minimumHeight(count: 2, cellMinimumHeight: 50, spacing: 4), 50 + 2 * 4)
  }
}
