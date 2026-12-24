import ThemeCore
import XCTest

/// Review finding 3 and the orchestrator's call (c), 2026-09-30: system-drawn controls (prominent and
/// default buttons, checkboxes, switches) take the root tint and draw WHITE labels and glyphs. The tint
/// they take is the accent darkened just enough for white to reach the 3:1 glyph bar; app-drawn accents
/// keep UseAI's exact accent. Both settings of `UseAIPalette.controlTintWhiteContrast` are tested, so
/// flipping it is one line.
final class ControlTintTests: XCTestCase {
  private let white = ThemeColor(hex: "ffffff")
  private let named = ThemeID.namedVariants.map(\.palette)

  // MARK: Option (c): darken for 3:1

  func testOptionCDarkensOnlyAuroraDark() {
    XCTAssertEqual(UseAIPalette.auroraDark.controlTint(whiteContrast: 3.0).hex, "#ed7118", "ff7a1a is 2.61:1")
    XCTAssertEqual(UseAIPalette.claudeDark.controlTint(whiteContrast: 3.0), UseAIPalette.claudeDark.accent, "3.12:1")
    XCTAssertEqual(UseAIPalette.harborLight.controlTint(whiteContrast: 3.0), UseAIPalette.harborLight.accent)
  }

  func testOptionCReachesThreeToOneAndDarkensNoMore() {
    for palette in named {
      let fraction = palette.accentDarkening(whiteContrast: 3.0)
      XCTAssertGreaterThanOrEqual(ThemeColor.contrast(white, palette.controlTint(whiteContrast: 3.0)), 3.0)
      if fraction > 0 {
        XCTAssertLessThan(ThemeColor.contrast(white, palette.accent.darkened(by: fraction - 0.005)), 3.0)
      }
    }
  }

  func testOptionCChecksTheWhiteGlyphPair() {
    for variant in ThemeID.namedVariants {
      let pairs = ThemeContrast.requiredPairs(
        for: variant.theme, systemIsDark: variant.systemIsDark, controlTintWhiteContrast: 3.0)
      let glyph = pairs.first { $0.name == "system control label/glyph (white) on the control tint" }
      XCTAssertEqual(glyph?.passes, true, variant.name)
    }
    XCTAssertFalse(
      ThemeContrast.knownExceptions(controlTintWhiteContrast: 3.0).contains { $0.pair.hasPrefix("system control") })
  }

  /// Review L7: the white-glyph pair measures the tint the app applies — the `.controlTint` role its
  /// root `.tint` takes — and the tint a simulated setting measures agrees with it at the shipped one.
  func testTheWhiteGlyphPairMeasuresTheTintTheAppApplies() throws {
    for variant in ThemeID.namedVariants {
      let applied = ThemeResolution.resolve(
        theme: variant.theme, systemIsDark: variant.systemIsDark, editorOverride: .automatic).roles.ink(.controlTint)
      let pair = try XCTUnwrap(
        ThemeContrast.requiredPairs(for: variant.theme, systemIsDark: variant.systemIsDark)
          .first { $0.name == "system control label/glyph (white) on the control tint" })
      XCTAssertEqual(pair.layers.map { ThemeInk.color($0) }, [applied], variant.name)
      XCTAssertEqual(
        ThemeInk.color(variant.palette.controlTint(whiteContrast: UseAIPalette.controlTintWhiteContrast)), applied,
        "\(variant.name): the simulated setting's tint")
    }
  }

  // MARK: Option (a): accept UseAI's accent

  func testOptionAKeepsTheAccentAndStatesTheFailingGlyphs() {
    for palette in named {
      XCTAssertEqual(palette.controlTint(whiteContrast: nil), palette.accent)
    }
    for variant in ThemeID.namedVariants {
      let pairs = ThemeContrast.requiredPairs(
        for: variant.theme, systemIsDark: variant.systemIsDark, controlTintWhiteContrast: nil)
      XCTAssertFalse(pairs.contains { $0.name.hasPrefix("system control") }, "\(variant.name): not a checked pair")
      XCTAssertEqual(pairs.filter { !$0.passes }.map(\.name), [], variant.name)
    }
    let stated = ThemeContrast.knownExceptions(controlTintWhiteContrast: nil).filter { $0.pair.hasPrefix("system control") }
    XCTAssertEqual(stated.map(\.theme), [.corc, .auroraDark], "only Corc's (dark olive accent) and Aurora's white glyphs fall below 3:1")
  }

  // MARK: Either option

  /// Small white button text at 4.5:1 would need a very dark orange; it is a stated exception.
  func testSmallWhiteButtonTextIsAStatedExceptionInTheDarkThemes() {
    for setting in [3.0, nil] as [Double?] {
      let stated = ThemeContrast.knownExceptions(controlTintWhiteContrast: setting)
        .filter { $0.pair == "small white button text on the control tint" }
      XCTAssertEqual(stated.map(\.theme), [.corc, .claudeDark, .auroraDark])
    }
  }

  /// The shipped setting: every theme's white glyphs are checked, or stated.
  func testTheShippedSettingChecksOrStatesEveryThemesWhiteGlyphs() {
    for variant in ThemeID.namedVariants {
      let passes = ThemeColor.contrast(white, variant.palette.controlTint) >= ContrastPair.graphic
      let stated = ThemeContrast.knownExceptions.contains {
        $0.theme == variant.theme && $0.systemIsDark ?? variant.systemIsDark == variant.systemIsDark
          && $0.pair.hasPrefix("system control")
      }
      XCTAssertTrue(passes || stated, "\(variant.name): below 3:1 and not stated")
    }
  }

  func testAppDrawnAccentsKeepUseAIsAccent() {
    let table = RoleTable.named(.auroraDark)
    XCTAssertEqual(table.ink(.accent), .color(UseAIPalette.auroraDark.accent))
    XCTAssertEqual(table.ink(.controlTint), .color(UseAIPalette.auroraDark.controlTint))
    XCTAssertEqual(RoleTable.system.ink(.controlTint), .system(.unmodified, opacity: 1), "System adds no tint")
  }
}
