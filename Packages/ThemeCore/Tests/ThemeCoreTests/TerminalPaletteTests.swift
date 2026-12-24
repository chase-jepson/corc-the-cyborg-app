import ThemeCore
import XCTest

/// Plan §7 and A1/A6: the terminal palettes as approved.
final class TerminalPaletteTests: XCTestCase {
  func testNamedPalettesUseTheThemeAndPinnedSelections() {
    for (palette, theme, selection) in [
      (TerminalPalette.claudeDark, UseAIPalette.claudeDark, "#5a382f"),
      (TerminalPalette.auroraDark, UseAIPalette.auroraDark, "#623418"),
      (TerminalPalette.harborLight, UseAIPalette.harborLight, "#abb6d3"),
    ] {
      XCTAssertEqual(palette.background, theme.bg)
      XCTAssertEqual(palette.foreground, theme.text)
      XCTAssertEqual(palette.caret, theme.accent)
      XCTAssertEqual(palette.caretText, theme.accentContrast, "A6: the glyph under a block caret")
      XCTAssertEqual(palette.selectionBackground?.hex, selection)
      XCTAssertEqual(palette.selectionForeground, theme.text)
      XCTAssertEqual(palette.ansi.count, 16)
      XCTAssertEqual(palette.ansi[1], theme.critical, "ANSI red is the theme's critical")
    }
    XCTAssertEqual(TerminalPalette.claudeDark.ansi[8], UseAIPalette.claudeDark.muted, "bright black is muted")
    XCTAssertEqual(TerminalPalette.auroraDark.ansi[8], UseAIPalette.auroraDark.muted, "bright black is muted")
    XCTAssertEqual(TerminalPalette.harborLight.ansi[7], UseAIPalette.harborLight.muted, "Harbor's white is muted")
  }

  func testHarborLightBrightCyanIsTheReadableValue() {
    // A13: the first draft's 0891b2 read 3.47:1.
    XCTAssertEqual(TerminalPalette.harborLight.ansi[14].hex, "#0a7690")
  }

  func testSystemLightHasAVisibleCaretAndKeepsSwiftTermsSelection() {
    let palette = TerminalPalette.systemLight
    XCTAssertEqual(palette.background.hex, "#ffffff")
    XCTAssertEqual(palette.foreground.hex, "#1d1d1f")
    XCTAssertEqual(palette.caret?.hex, "#1d1d1f")
    XCTAssertEqual(palette.caretText?.hex, "#ffffff")
    XCTAssertNil(palette.selectionBackground)
    XCTAssertFalse(palette.isDark)
  }

  /// A configured palette that left the caret to SwiftTerm would skip the caret pairs — a pass on paper
  /// only (SwiftTerm's light-mode caret is #e0e0e0, 1.3:1 on white). Every configured palette sets it.
  func testEveryConfiguredPaletteSetsItsCaret() {
    for palette in [TerminalPalette.systemLight, .claudeDark, .auroraDark, .harborLight, .corcLight, .corcDark] {
      XCTAssertNotNil(palette.caret)
      XCTAssertNotNil(palette.caretText)
    }
  }

  func testSwiftTermDefaultsAreTodaysPanes() {
    let defaults = TerminalPalette.swiftTermDefaults
    XCTAssertEqual(defaults.foreground.hex, "#8a8a8a")
    XCTAssertEqual(defaults.background.hex, "#000000")
    XCTAssertEqual(defaults.selectionBackground?.hex, "#00a6b2")
    XCTAssertEqual(defaults.ansi.map(\.hex).prefix(3), ["#000000", "#c23621", "#25bc24"])
    XCTAssertTrue(defaults.isDark)
  }
}
