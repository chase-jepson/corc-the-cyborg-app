import XCTest

@testable import FileWorkspaceCore

final class HighlightBudgetTests: XCTestCase {
  private func lines(_ count: Int, width: Int = 10) -> String {
    String(repeating: String(repeating: "x", count: width - 1) + "\n", count: count)
  }

  func testPlainTextIsNeverHighlighted() {
    XCTAssertFalse(HighlightBudget.allowsHighlighting("let x = 1", as: .plainText))
  }

  func testANamedLanguageIsHighlightedUpTo10000Lines() {
    XCTAssertTrue(HighlightBudget.allowsHighlighting(lines(10_000), as: .named("swift")))
    XCTAssertFalse(HighlightBudget.allowsHighlighting(lines(10_001), as: .named("swift")))
  }

  /// Long lines: 400 lines of minified JSON can pass the line limit and still take seconds.
  func testANamedLanguageIsHighlightedUpTo512KiB() {
    let atLimit = String(repeating: "x", count: 512 * 1024)
    XCTAssertTrue(HighlightBudget.allowsHighlighting(atLimit, as: .named("json")))
    XCTAssertFalse(HighlightBudget.allowsHighlighting(atLimit + "x", as: .named("json")))
  }

  /// A guess tries all 192 languages: ~2.9 ms a line against ~0.12 ms for a named one.
  func testAGuessIsAllowedOnlyOnSmallFiles() {
    XCTAssertTrue(HighlightBudget.allowsHighlighting(lines(300), as: .autoDetect))
    XCTAssertFalse(HighlightBudget.allowsHighlighting(lines(301), as: .autoDetect))
    let atLimit = String(repeating: "x", count: 16 * 1024)
    XCTAssertTrue(HighlightBudget.allowsHighlighting(atLimit, as: .autoDetect))
    XCTAssertFalse(HighlightBudget.allowsHighlighting(atLimit + "x", as: .autoDetect))
  }

  func testLimitsCountUTF8BytesNotCharacters() {
    let multibyte = String(repeating: "é", count: 8 * 1024 + 1)  // 16 KiB + 2 bytes
    XCTAssertFalse(HighlightBudget.allowsHighlighting(multibyte, as: .autoDetect))
  }
}
