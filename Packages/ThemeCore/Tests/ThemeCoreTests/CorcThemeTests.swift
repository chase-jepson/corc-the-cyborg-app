import XCTest

@testable import ThemeCore

/// Plan §4.9: Corc follows macOS light and dark (two palettes, nothing forced), and both palettes keep
/// the contrast bars like every other theme.
final class CorcThemeTests: XCTestCase {
  private func resolve(dark: Bool) -> ThemeResolution {
    ThemeResolution.resolve(theme: .corc, systemIsDark: dark, editorOverride: .automatic)
  }

  func testCorcFollowsMacOSAndForcesNothing() {
    let light = resolve(dark: false)
    let dark = resolve(dark: true)
    XCTAssertNil(light.forcedAppearance)
    XCTAssertNil(dark.forcedAppearance)
    XCTAssertEqual(light.appearance, .light)
    XCTAssertEqual(dark.appearance, .dark)
    XCTAssertEqual(light.roles, .named(.corcLight))
    XCTAssertEqual(dark.roles, .named(.corcDark))
    XCTAssertEqual(light.terminal, .corcLight)
    XCTAssertEqual(dark.terminal, .corcDark)
    XCTAssertEqual(light.editor, EditorLook(appearance: .light, palette: .named(.corcLight), forcesViewAppearance: false))
    XCTAssertEqual(dark.editor, EditorLook(appearance: .dark, palette: .named(.corcDark), forcesViewAppearance: false))
  }

  func testProgramsAreToldTheTerminalsAppearance() {
    XCTAssertFalse(resolve(dark: false).terminalIsDark)
    XCTAssertEqual(resolve(dark: false).colorFGBG, "0;15")
    XCTAssertTrue(resolve(dark: true).terminalIsDark)
    XCTAssertEqual(resolve(dark: true).colorFGBG, "15;0")
  }

  func testTheLabelAndTheFixedPaletteRule() {
    XCTAssertEqual(ThemeID.corc.displayName, "Corc (default)")
    XCTAssertEqual(ThemeID.system.displayName, "System")
    XCTAssertNil(ThemeID.corc.palette, "Corc has no single palette")
    XCTAssertEqual(ThemeID.corc.palette(systemIsDark: true), .corcDark)
    XCTAssertEqual(ThemeID.corc.palette(systemIsDark: false), .corcLight)
    XCTAssertNil(ThemeID.system.palette(systemIsDark: true))
    XCTAssertEqual(ThemeID.harborLight.palette(systemIsDark: true), .harborLight)
  }

  /// The shared list the other suites loop over must hold every named look.
  func testTheNamedVariantsHoldEveryFixedThemeAndBothCorcPalettes() {
    XCTAssertEqual(
      ThemeID.namedVariants.map(\.name), ["Coral Dark", "Aurora Dark", "Harbor Light", "Corc light", "Corc dark"])
    XCTAssertEqual(ThemeID.namedVariants.map(\.palette), [.claudeDark, .auroraDark, .harborLight, .corcLight, .corcDark])
  }

  func testBothAppearancesPassEveryPair() {
    for systemIsDark in [false, true] {
      let pairs = ThemeContrast.requiredPairs(for: .corc, systemIsDark: systemIsDark)
      XCTAssertGreaterThan(pairs.count, 50)
      let failures = pairs.filter { !$0.passes }.map {
        "\(systemIsDark ? "dark" : "light"): \($0.name) \(String(format: "%.2f", $0.ratio)) < \($0.minimum)"
      }
      XCTAssertEqual(failures, [])
    }
  }

  /// Corc's one known exception is the small white button text on the dark palette's olive tint.
  func testKnownExceptionsForCorcAreNamedAndMinimal() {
    let corc = ThemeContrast.knownExceptions.filter { $0.theme == .corc }
    XCTAssertEqual(corc.map(\.pair), [ThemeContrast.smallWhiteTextException])
    XCTAssertEqual(corc.map(\.systemIsDark), [true], "dark only")
  }
}
