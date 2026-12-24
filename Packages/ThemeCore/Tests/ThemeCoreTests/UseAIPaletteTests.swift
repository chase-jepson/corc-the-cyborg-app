import ThemeCore
import XCTest

/// A13: ThemeCore's UseAI palettes equal UseAI's own source. `Fixtures/useai-palettes.json` is written by
/// `Tools/extract-useai-palettes.py` from UseAI's style.css and main.js (source commit recorded in it),
/// so this compares against UseAI, not against a copy of this table.
final class UseAIPaletteTests: XCTestCase {
  func testEveryRoleEqualsUseAISource() throws {
    let fixture = try Fixture.json("useai-palettes.json")
    let source = try XCTUnwrap(fixture["themes"] as? [String: [String: String]])
    let pairs: [(String, UseAIPalette)] = [
      ("claude-dark", .claudeDark), ("aurora-dark", .auroraDark), ("harbor-light", .harborLight),
    ]
    XCTAssertEqual(Set(source.keys), Set(pairs.map(\.0)), "UseAI's theme list changed")
    for (name, palette) in pairs {
      let roles = try XCTUnwrap(source[name])
      let ours: [String: ThemeColor] = [
        "bg": palette.bg, "card": palette.card, "card-border": palette.cardBorder, "text": palette.text,
        "muted": palette.muted, "accent": palette.accent, "ok": palette.ok, "warning": palette.warning,
        "critical": palette.critical, "track": palette.track, "overlay": palette.overlay,
        "accent-contrast": palette.accentContrast,
      ]
      XCTAssertEqual(Set(roles.keys), Set(ours.keys), "\(name): role list")
      for (role, css) in roles {
        let expected = try XCTUnwrap(ThemeColor(css: css), "\(name).\(role): unparsable \(css)")
        XCTAssertEqual(ours[role], expected, "\(name).\(role) should be UseAI's \(css)")
      }
    }
  }

  func testFixtureNamesItsSource() throws {
    let fixture = try Fixture.json("useai-palettes.json")
    let commit = try XCTUnwrap(fixture["commit"] as? String)
    XCTAssertEqual(commit.count, 40, "a full commit hash")
    XCTAssertFalse(commit.contains("dirty"), "extracted from a clean UseAI checkout")
  }

  /// Q1 (owner ruling 2026-09-30): only the two dark themes get a lighter error-text red.
  func testErrorTextIsUseAIsRedExceptTheOwnerApprovedDarkThemeFix() {
    XCTAssertEqual(UseAIPalette.claudeDark.criticalText.hex, "#e46868")
    XCTAssertEqual(UseAIPalette.auroraDark.criticalText.hex, "#f05454")
    XCTAssertEqual(UseAIPalette.harborLight.criticalText, UseAIPalette.harborLight.critical)
  }

  func testAppearances() {
    XCTAssertEqual(UseAIPalette.claudeDark.appearance, .dark)
    XCTAssertEqual(UseAIPalette.auroraDark.appearance, .dark)
    XCTAssertEqual(UseAIPalette.harborLight.appearance, .light)
  }
}
