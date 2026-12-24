import XCTest

@testable import FileWorkspaceCore

final class PlainTextStylerTests: XCTestCase {
  func testPreservesTheExactTextContent() {
    let styled = PlainTextStyler.attributedString(for: "let x = 1")
    XCTAssertEqual(styled.string, "let x = 1")
  }

  func testUsesAMonospacedFont() throws {
    let styled = PlainTextStyler.attributedString(for: "x")
    let font = try XCTUnwrap(styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    XCTAssertTrue(font.isFixedPitch)
  }

  func testUsesTheSystemMonospacedFontAtTheEditorSize() {
    let styled = PlainTextStyler.attributedString(for: "x")
    XCTAssertEqual(
      styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
      NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
  }

  /// A fixed color (or none, which draws black) is unreadable in one of the two appearances.
  func testUsesTheDynamicTextColor() {
    let styled = PlainTextStyler.attributedString(for: "x")
    XCTAssertEqual(
      styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .textColor)
  }
}
