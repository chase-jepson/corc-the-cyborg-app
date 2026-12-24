import CoreGraphics
import XCTest

@testable import CommandOSShell

final class PaneSplitTests: XCTestCase {
  private let split = PaneSplit(leadingMinimum: 430, trailingMinimum: 260, dividerThickness: 1)

  func testTheFractionIsUsedWhenBothMinimumsFit() {
    XCTAssertEqual(split.leadingLength(total: 1001, fraction: 0.6), 600)
    XCTAssertEqual(split.trailingLength(total: 1001, fraction: 0.6), 400)
  }

  func testTheLeadingPaneNeverGoesBelowItsMinimum() {
    XCTAssertEqual(split.leadingLength(total: 1001, fraction: 0.1), 430)
  }

  func testTheTrailingPaneNeverGoesBelowItsMinimum() {
    XCTAssertEqual(split.leadingLength(total: 1001, fraction: 0.95), 740)
    XCTAssertEqual(split.trailingLength(total: 1001, fraction: 0.95), 260)
  }

  /// The regression this type exists for: the panes and divider always add up to exactly the total,
  /// so a pane can never extend under its neighbor (or the window's sidebar).
  func testThePanesAlwaysFillExactlyTheTotal() {
    for total in stride(from: CGFloat(0), through: 2400, by: 37) {
      for fraction in stride(from: CGFloat(-0.2), through: 1.2, by: 0.1) {
        let leading = split.leadingLength(total: total, fraction: fraction)
        let trailing = split.trailingLength(total: total, fraction: fraction)
        XCTAssertGreaterThanOrEqual(leading, 0)
        XCTAssertGreaterThanOrEqual(trailing, 0)
        XCTAssertEqual(leading + trailing + 1, max(total, 1), accuracy: 0.001, "total \(total) fraction \(fraction)")
      }
    }
  }

  func testTooSmallATotalKeepsTheTrailingMinimumFirst() {
    XCTAssertEqual(split.trailingLength(total: 600, fraction: 0.5), 260)
    XCTAssertEqual(split.leadingLength(total: 600, fraction: 0.5), 339)
  }

  func testADragIsClampedToTheMinimums() {
    XCTAssertEqual(split.fraction(forLeadingLength: 100, total: 1001), 0.43, accuracy: 0.0001)
    XCTAssertEqual(split.fraction(forLeadingLength: 700, total: 1001), 0.7, accuracy: 0.0001)
    XCTAssertEqual(split.fraction(forLeadingLength: 990, total: 1001), 0.74, accuracy: 0.0001)
  }

  func testMinimumTotal() {
    XCTAssertEqual(split.minimumTotal, 691)
  }
}
