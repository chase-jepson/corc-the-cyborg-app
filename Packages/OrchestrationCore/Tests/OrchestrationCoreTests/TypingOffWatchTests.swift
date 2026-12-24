import Foundation
import XCTest
@testable import OrchestrationCore

/// CX8e: the toggle's edge, for the rotation service's tick.
final class TypingOffWatchTests: XCTestCase {
  private let one = UUID()
  private let two = UUID()

  /// ⟲ Each pane is told once, when it goes off. Back on and off again, it's told again.
  func testEachPaneIsToldOnceWhenItGoesOff() {
    var watch = TypingOffWatch()
    XCTAssertEqual(watch.update(off: []), [])
    XCTAssertEqual(watch.update(off: [one]), [one])
    XCTAssertEqual(watch.update(off: [one]), [], "still off: no second word")
    XCTAssertEqual(watch.update(off: [one, two]), [two])
    XCTAssertEqual(watch.update(off: [two]), [])
    XCTAssertEqual(watch.update(off: [one, two]), [one], "back on, then off again")
  }
}
