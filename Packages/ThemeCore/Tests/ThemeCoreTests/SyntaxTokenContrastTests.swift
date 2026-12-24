import ThemeCore
import XCTest

/// Plan §8: the syntax themes the editor keeps (`github-dark` for the dark themes, `xcode` for Harbor
/// Light) stay readable on each named editor background. Token colors come from HighlighterSwift 3.1.0
/// (`Fixtures/syntax-tokens.json`, written by `Tools/extract-syntax-tokens.py`). The pinned exceptions
/// all exist in System today: github-dark section headings, xcode CSS selectors, and xcode's
/// `.xml .hljs-meta` rule (TH3 confirms whether that one ever reaches the editor).
final class SyntaxTokenContrastTests: XCTestCase {
  private let exceptions: Set<String> = [
    "github-dark #1f6feb", "xcode #9b703f", "xcode #c0c0c0",
  ]

  private func tokens(_ theme: String) throws -> [(selectors: String, color: ThemeColor)] {
    let fixture = try Fixture.json("syntax-tokens.json")
    XCTAssertEqual(fixture["source"] as? String, "HighlighterSwift 3.1.0: Sources/Assets/styles")
    let themes = try XCTUnwrap(fixture["themes"] as? [String: [[String: String]]])
    return try XCTUnwrap(themes[theme]).map { ($0["selectors"]!, ThemeColor(hex: $0["color"]!)) }
  }

  func testTokensPassOnEveryNamedEditorBackgroundExceptThePinnedOnes() throws {
    var seenExceptions: Set<String> = []
    for variant in ThemeID.namedVariants {
      let theme = variant.name
      let syntax = variant.palette.appearance == .dark ? "github-dark" : "xcode"
      let background = EditorPalette.named(variant.palette).background
      for token in try tokens(syntax) {
        let ratio = ThemeColor.contrast(token.color, background)
        let key = "\(syntax) \(token.color.hex)"
        if exceptions.contains(key) {
          seenExceptions.insert(key)
          continue
        }
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(theme): \(token.selectors) \(token.color.hex)")
      }
    }
    XCTAssertEqual(seenExceptions, exceptions, "every pinned exception is still in the CSS")
  }

  func testThePinnedExceptionsAreNoWorseThanSystemToday() throws {
    // System today: github-dark on #1e1e1e, xcode on white.
    let checks: [(String, ThemeColor, ThemeColor, ThemeColor)] = [
      ("github-dark headings", ThemeColor(hex: "1f6feb"), ThemeColor(hex: "1e1e1e"), UseAIPalette.claudeDark.bg),
      ("github-dark headings", ThemeColor(hex: "1f6feb"), ThemeColor(hex: "1e1e1e"), UseAIPalette.auroraDark.bg),
    ]
    for (name, token, today, named) in checks {
      XCTAssertGreaterThan(ThemeColor.contrast(token, named), ThemeColor.contrast(token, today), name)
    }
    // Harbor Light's paper is a little darker than white: xcode's selectors lose 0.26 (4.39 → 4.13).
    let selector = ThemeColor(hex: "9b703f")
    XCTAssertEqual(ThemeColor.contrast(selector, UseAIPalette.harborLight.bg), 4.13, accuracy: 0.01)
    // Corc's pinned drops, as measured (review-th1): its cream page is darker than white, so xcode's
    // selector loses 0.34 (4.39 -> 4.05) and its pale gray (#c0c0c0, an XML meta rule) reads 1.68; dark
    // github-dark headings on the ink read 4.05 (System today: github-dark on #1e1e1e).
    let corcLight = UseAIPalette.corcLight.bg
    XCTAssertEqual(ThemeColor.contrast(selector, corcLight), 4.05, accuracy: 0.01)
    XCTAssertEqual(ThemeColor.contrast(ThemeColor(hex: "c0c0c0"), corcLight), 1.68, accuracy: 0.01)
    XCTAssertEqual(ThemeColor.contrast(ThemeColor(hex: "1f6feb"), UseAIPalette.corcDark.bg), 4.05, accuracy: 0.01)
  }
}
