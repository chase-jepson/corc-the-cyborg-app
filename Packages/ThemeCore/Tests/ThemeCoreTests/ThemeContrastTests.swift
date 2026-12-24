import ThemeCore
import XCTest

/// Plan §10 and A6/A13: every pair a named theme draws, and every configured terminal palette, keeps
/// its WCAG bar. A failure names the theme, the pair and the ratio.
final class ThemeContrastTests: XCTestCase {
  private func failures(_ pairs: [ContrastPair], _ label: String) -> [String] {
    pairs.filter { !$0.passes }.map { "\(label): \($0.name) \(String(format: "%.2f", $0.ratio)) < \($0.minimum)" }
  }

  func testEveryNamedThemePassesEveryPair() {
    for variant in ThemeID.namedVariants {
      let pairs = ThemeContrast.requiredPairs(for: variant.theme, systemIsDark: variant.systemIsDark)
      XCTAssertGreaterThan(pairs.count, 50, "\(variant.name): roles, terminal and editor pairs")
      XCTAssertEqual(failures(pairs, variant.name), [])
    }
  }

  func testSystemLightTerminalPassesToo() {
    XCTAssertEqual(failures(ThemeContrast.terminalPairs(.systemLight), "System Light"), [])
  }

  /// Fail closed: a palette that leaves the caret to SwiftTerm is measured with SwiftTerm's own caret
  /// (#e0e0e0 on light, 1.3:1), so it fails instead of skipping the pair.
  func testALightPaletteWithoutACaretFails() {
    let bare = TerminalPalette(
      foreground: ThemeColor(hex: "1d1d1f"), background: ThemeColor(hex: "ffffff"), caret: nil, caretText: nil,
      selectionBackground: nil, selectionForeground: nil, ansi: TerminalPalette.systemLight.ansi)
    let failing = ThemeContrast.terminalPairs(bare).filter { !$0.passes }.map(\.name)
    XCTAssertEqual(failing, ["terminal caret (SwiftTerm's own)"])
  }

  /// System dark keeps SwiftTerm's untouched caret (today's look): the documented exception, measured on
  /// black as SwiftTerm resolves it in dark mode.
  func testSystemDarksUntouchedCaretReadsOnBlack() {
    let caret = TerminalPalette.swiftTermCaret(isDark: true)
    XCTAssertEqual(caret.hex, "#696969")
    let pair = ContrastPair("System dark caret", caret, on: [ThemeColor(hex: "000000")], minimum: ContrastPair.graphic)
    XCTAssertTrue(pair.passes, String(format: "%.2f", pair.ratio))
  }

  func testTheAccentPairsAreNamedForWhatTheyMeasure() {
    let names = ThemeContrast.requiredPairs(for: .auroraDark, systemIsDark: false).map(\.name)
    XCTAssertTrue(names.contains("label on an app-drawn accent fill"))
    XCTAssertEqual(
      names.contains("system control label/glyph (white) on the control tint"),
      UseAIPalette.controlTintWhiteContrast != nil, "checked unless the control tint is turned off")
    XCTAssertFalse(names.contains { $0.contains("prominent button") })
  }

  func testButtonLabelsAreMeasuredOnTheirBezels() {
    let names = ThemeContrast.requiredPairs(for: .claudeDark, systemIsDark: false).map(\.name)
    XCTAssertTrue(names.contains("button label on its bezel"))
    XCTAssertTrue(names.contains("button label on its bezel, on a content strip"))
    XCTAssertTrue(names.contains(ThemeContrast.disabledButtonPair))
  }

  /// M1: a selected row in a focused list is filled with macOS's own selection color whatever the
  /// theme, so its labels use macOS's selected-text color (white) — checked on the Graphite and the
  /// default blue selection.
  func testLabelsOnMacOSSelectionKeepTheTextBar() {
    let pairs = ThemeContrast.macOSSelectionPairs
    XCTAssertEqual(pairs.map(\.name), [
      "label on macOS's selection (Graphite #717171)", "label on macOS's selection (blue #0058d0)",
    ])
    XCTAssertEqual(failures(pairs, "macOS selection"), [])
  }

  func testSystemHasNoNamedPairs() {
    XCTAssertTrue(ThemeContrast.requiredPairs(for: .system, systemIsDark: false).isEmpty, "System's chrome is macOS's own")
  }

  /// The two Q1 failures stay fixed: UseAI's own red as error text would fail on a card.
  func testUseAIsRedWouldFailAsTextOnACardInTheDarkThemes() {
    for palette in [UseAIPalette.claudeDark, .auroraDark] {
      let raw = ContrastPair("raw critical on card", palette.critical, on: [palette.card], minimum: ContrastPair.text)
      XCTAssertFalse(raw.passes, "the reason criticalText exists")
      let fixed = ContrastPair("criticalText on card", palette.criticalText, on: [palette.card], minimum: ContrastPair.text)
      XCTAssertTrue(fixed.passes, String(format: "%.2f", fixed.ratio))
    }
  }

  func testTranslucentLayersAreCompositedBeforeMeasuring() {
    let pair = ContrastPair(
      "muted on subtle fill over card", UseAIPalette.claudeDark.muted,
      on: [UseAIPalette.claudeDark.bg, UseAIPalette.claudeDark.card, UseAIPalette.claudeDark.track.opacity(0.25)],
      minimum: ContrastPair.text)
    XCTAssertEqual(pair.ratio, 4.57, accuracy: 0.01)
  }
}
