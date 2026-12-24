import XCTest

@testable import SessionPaneCore

/// A terminal host smaller than `PaneSize.smallestUsable` is a layout pass's momentary squeeze: the
/// terminal keeps its size instead of re-wrapping its buffer. SwiftTerm's columns are the host's width
/// minus its scroller reserve, so the reserve counts.
final class PaneSizeUsableTests: XCTestCase {
  private let cellWidth: CGFloat = 8
  private let cellHeight: CGFloat = 17
  private let scroller: CGFloat = 15

  func testEightColumnsBesideTheScrollerAreUsable() {
    XCTAssertTrue(
      PaneSize.isUsable(
        width: 8 * cellWidth + scroller, height: 2 * cellHeight, cellWidth: cellWidth, cellHeight: cellHeight,
        reservedWidth: scroller))
  }

  /// Eight cells wide, but the scroller takes two of them: SwiftTerm would re-wrap at 6 columns.
  func testTheScrollerReserveCounts() {
    XCTAssertFalse(
      PaneSize.isUsable(
        width: 8 * cellWidth, height: 2 * cellHeight, cellWidth: cellWidth, cellHeight: cellHeight,
        reservedWidth: scroller))
  }

  /// A cell laid out at exactly its minimum height can lose a fraction of a point to rounding.
  func testAHairUnderTwoRowsStillCounts() {
    XCTAssertTrue(
      PaneSize.isUsable(
        width: 80 * cellWidth, height: 2 * cellHeight - 0.3, cellWidth: cellWidth, cellHeight: cellHeight,
        reservedWidth: scroller))
  }

  func testASqueezedHostIsNotUsable() {
    XCTAssertFalse(
      PaneSize.isUsable(
        width: 2 * cellWidth + scroller, height: 30 * cellHeight, cellWidth: cellWidth, cellHeight: cellHeight,
        reservedWidth: scroller))
    XCTAssertFalse(
      PaneSize.isUsable(
        width: 80 * cellWidth, height: 1.5 * cellHeight, cellWidth: cellWidth, cellHeight: cellHeight,
        reservedWidth: scroller))
  }
}
