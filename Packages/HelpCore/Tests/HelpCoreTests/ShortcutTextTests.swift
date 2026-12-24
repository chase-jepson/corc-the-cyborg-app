import HelpCore
import XCTest

/// Finding shortcut glyphs in prose (so a topic cannot name a key the catalog does not have) and
/// splitting a table cell into key caps.
final class ShortcutTextTests: XCTestCase {
  func testFindsEveryGlyphShortcutIncludingWrongSpellings() {
    let text = "Press ⌘P, then ⇧⌘F. Sessions use ⌘1–⌘9. Not ⌘⇧F or ⌘-click; the ⌥ key alone is fine."

    XCTAssertEqual(ShortcutText.glyphRuns(in: text), ["⌘P", "⇧⌘F", "⌘1–⌘9", "⌘⇧F", "⌘-"])
  }

  func testTheCatalogKnowsEachChordAndEachRange() {
    let known = ShortcutText.catalogDisplays

    XCTAssertTrue(known.isSuperset(of: ["⌘P", "⇧⌘F", "⌘1–⌘9", "⌘5", "⇧⌘↩", "⌥⌘O"]))
    XCTAssertFalse(known.contains("⌘⇧F"))
  }

  func testSplitsAShortcutCellIntoKeyCaps() {
    XCTAssertEqual(
      ShortcutText.keyCapTokens("⌘G / ⇧⌘G"), [.key("⌘G"), .separator(" / "), .key("⇧⌘G")])
    XCTAssertEqual(ShortcutText.keyCapTokens("⌘1–⌘9"), [.key("⌘1"), .separator("–"), .key("⌘9")])
    XCTAssertEqual(ShortcutText.keyCapTokens("Return"), [.key("Return")])
    XCTAssertEqual(ShortcutText.keyCapTokens("⌥⌘O"), [.key("⌥⌘O")])
  }

  func testOrdinaryTextIsNotKeyCaps() {
    XCTAssertNil(ShortcutText.keyCapTokens("Quick Open"))
    XCTAssertNil(ShortcutText.keyCapTokens("Press Return"))
    XCTAssertNil(ShortcutText.keyCapTokens("P"))
    XCTAssertNil(ShortcutText.keyCapTokens("⌘G /"))
    XCTAssertNil(ShortcutText.keyCapTokens(""))
  }
}
