import XCTest

@testable import SessionPaneCore

final class ElapsedFormatterTests: XCTestCase {
  private func text(seconds: UInt64) -> String {
    ElapsedFormatter.string(nanoseconds: seconds * 1_000_000_000)
  }

  func testFormatsSecondsMinutesAndHours() {
    XCTAssertEqual(text(seconds: 0), "0s")
    XCTAssertEqual(text(seconds: 59), "59s")
    XCTAssertEqual(text(seconds: 60), "1m")
    XCTAssertEqual(text(seconds: 3_599), "59m")
    XCTAssertEqual(text(seconds: 3_600), "1h 00m")
    XCTAssertEqual(text(seconds: 3 * 3_600 + 5 * 60), "3h 05m")
  }

  func testTruncatesPartialSeconds() {
    XCTAssertEqual(ElapsedFormatter.string(nanoseconds: 1_999_999_999), "1s")
  }
}
