import ThemeCore
import XCTest

/// QA F1 (2026-09-30): the New Session toolbar button's white label read 1.66:1 on Graphite in light
/// mode. White stays where it reaches the threshold on the tint (the strict 4.5:1 ships; 3:1 is the
/// one-line alternative); below it the label turns dark and keeps the text bar. Each test covers both settings.
final class ProminentLabelTests: XCTestCase {
  /// macOS 27's accent colors (`NSColor.controlAccentColor` for Graphite, the system colors the other
  /// accents use; multicolor is blue, the app has no accent color of its own), read on this Mac on
  /// 2026-09-30 in the light and dark appearance.
  static let macOSAccents: [(String, ThemeColor)] = [
    ("Graphite light", ThemeColor(hex: "989898")), ("Graphite dark", ThemeColor(hex: "8c8c8c")),
    ("blue light", ThemeColor(hex: "0088ff")), ("blue dark", ThemeColor(hex: "0091ff")),
    ("purple light", ThemeColor(hex: "cb30e0")), ("purple dark", ThemeColor(hex: "db34f2")),
    ("pink light", ThemeColor(hex: "ff2d55")), ("pink dark", ThemeColor(hex: "ff375f")),
    ("red light", ThemeColor(hex: "ff383c")), ("red dark", ThemeColor(hex: "ff4245")),
    ("orange light", ThemeColor(hex: "ff8d28")), ("orange dark", ThemeColor(hex: "ff9230")),
    ("yellow light", ThemeColor(hex: "ffcc00")), ("yellow dark", ThemeColor(hex: "ffd600")),
    ("green light", ThemeColor(hex: "34c759")), ("green dark", ThemeColor(hex: "30d158")),
  ]

  private let lenient = ContrastPair.graphic
  private let strict = ContrastPair.text

  /// The names whose label turns dark at `whiteMinimum`, and a failure line for any label below its bar.
  private func accents(whiteMinimum: Double) -> (dark: [String], failures: [String]) {
    var dark: [String] = []
    var failures: [String] = []
    for (name, accent) in Self.macOSAccents {
      let label = ProminentLabel.ink(on: accent, whiteMinimum: whiteMinimum)
      if label == ProminentLabel.dark { dark.append(name) }
      let ratio = ThemeColor.contrast(label, accent)
      if ratio < ProminentLabel.minimum(for: label, whiteMinimum: whiteMinimum) {
        failures.append("\(name) \(label.hex) \(String(format: "%.2f", ratio))")
      }
    }
    return (dark, failures)
  }

  /// At 3:1 the glass left Coral Dark's and Aurora Dark's white at about 2.5:1 (below).
  func testTheStrictSettingShips() {
    XCTAssertEqual(ProminentLabel.whiteMinimum, ContrastPair.text)
  }

  /// At 3:1, macOS's white stays on blue, purple, pink, red and Graphite dark; the rest turn dark.
  func testAtThreeToOneOnlyTheAccentsWhiteMissesTurnDark() {
    let result = accents(whiteMinimum: lenient)
    XCTAssertEqual(result.dark, [
      "Graphite light", "orange light", "orange dark", "yellow light", "yellow dark", "green light", "green dark",
    ])
    XCTAssertEqual(result.failures, [])
  }

  /// At 4.5:1 every macOS 27 accent turns dark: white misses the text bar on all of them, even on the
  /// plain tint (purple is the best at 4.17:1).
  func testAtTheTextBarEveryMacOSAccentTurnsDark() {
    let result = accents(whiteMinimum: strict)
    XCTAssertEqual(result.dark, Self.macOSAccents.map(\.0))
    XCTAssertEqual(result.failures, [])
  }

  /// Named themes: at 3:1 all three keep white (their control tints were made for white at 3:1); at
  /// 4.5:1 Coral Dark and Aurora Dark take their text-on-accent. Every New Session pair passes.
  func testEveryNamedThemesNewSessionLabelPassesAtBothSettings() {
    for (whiteMinimum, darkThemes) in [(lenient, [ThemeID]()), (strict, [.claudeDark, .auroraDark])] {
      for variant in ThemeID.namedVariants {
        let theme = variant.theme
        let pair = ThemeContrast.requiredPairs(
          for: theme, systemIsDark: variant.systemIsDark, newSessionWhiteMinimum: whiteMinimum)
          .first { $0.name == ThemeContrast.newSessionLabelPair }
        let label = "\(variant.name) at \(whiteMinimum)"
        XCTAssertEqual(pair?.passes, true, "\(label) \(pair.map { String(format: "%.2f", $0.ratio) } ?? "missing")")
        guard theme != .corc else { continue }  // Corc picks its label by its own tint; the pair above is its guard.
        XCTAssertEqual(pair?.foreground == ProminentLabel.light, !darkThemes.contains(theme), label)
      }
    }
  }

  /// On the fills headed QA measured on screen (the glass lightens the tint), with the label each
  /// setting picks from the plain tint: at 3:1, Coral Dark's and Aurora Dark's white falls to about
  /// 2.5:1 on the glass; at 4.5:1 every measured fill keeps the text bar.
  func testOnTheMeasuredGlassOnlyTheStrictSettingKeepsEveryLabelsBar() {
    let measured: [(String, tint: ThemeColor, dark: ThemeColor, glass: ThemeColor)] = [
      ("System light, Graphite", ThemeColor(hex: "989898"), ProminentLabel.dark, ThemeColor(hex: "c9c9c9")),
      ("Coral Dark", UseAIPalette.claudeDark.controlTint, UseAIPalette.claudeDark.accentContrast,
       ThemeColor(hex: "e39172")),
      ("Aurora Dark", UseAIPalette.auroraDark.controlTint, UseAIPalette.auroraDark.accentContrast,
       ThemeColor(hex: "f28929")),
      ("Harbor Light", UseAIPalette.harborLight.controlTint, UseAIPalette.harborLight.accentContrast,
       ThemeColor(hex: "224792")),
    ]
    func below(_ bar: Double, whiteMinimum: Double) -> [String] {
      measured.filter { _, tint, dark, glass in
        ThemeColor.contrast(ProminentLabel.ink(on: tint, dark: dark, whiteMinimum: whiteMinimum), glass) < bar
      }.map(\.0)
    }
    XCTAssertEqual(below(3, whiteMinimum: lenient), ["Coral Dark", "Aurora Dark"])
    XCTAssertEqual(below(ContrastPair.text, whiteMinimum: strict), [])
  }
}
