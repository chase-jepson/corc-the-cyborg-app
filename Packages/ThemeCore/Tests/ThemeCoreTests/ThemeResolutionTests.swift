import ThemeCore
import XCTest

/// A1: `resolve(theme:systemIsDark:editorOverride:)` over its whole input table — the only testable
/// form of what the app applies (the app has no test target).
final class ThemeResolutionTests: XCTestCase {
  private func resolve(_ theme: ThemeID, dark: Bool, _ editor: EditorOverride = .automatic) -> ThemeResolution {
    ThemeResolution.resolve(theme: theme, systemIsDark: dark, editorOverride: editor)
  }

  func testSystemFollowsMacOSAndForcesNothing() {
    let dark = resolve(.system, dark: true)
    XCTAssertNil(dark.forcedAppearance)
    XCTAssertEqual(dark.appearance, .dark)
    XCTAssertNil(dark.terminal, "System dark leaves every terminal view unconfigured: today, pixel for pixel")
    XCTAssertEqual(dark.roles, .system)

    let light = resolve(.system, dark: false)
    XCTAssertNil(light.forcedAppearance)
    XCTAssertEqual(light.appearance, .light)
    XCTAssertEqual(light.terminal, .systemLight, "Q3 changed: System terminals turn light in light mode")
    XCTAssertEqual(light.roles, .system)
  }

  func testNamedThemesForceTheirAppearanceWhateverMacOSUses() {
    let expected: [(ThemeID, ThemeAppearance, TerminalPalette)] = [
      (.claudeDark, .dark, .claudeDark), (.auroraDark, .dark, .auroraDark), (.harborLight, .light, .harborLight),
    ]
    for (theme, appearance, terminal) in expected {
      for systemIsDark in [false, true] {
        let resolution = resolve(theme, dark: systemIsDark)
        XCTAssertEqual(resolution.forcedAppearance, appearance, "\(theme), macOS dark \(systemIsDark)")
        XCTAssertEqual(resolution.appearance, appearance)
        XCTAssertEqual(resolution.terminal, terminal)
        XCTAssertEqual(resolution.roles, .named(theme.palette!))
      }
      XCTAssertEqual(resolve(theme, dark: false), resolve(theme, dark: true), "\(theme) ignores macOS")
    }
  }

  func testEditorLookForEveryOverride() {
    // Automatic follows the app theme.
    XCTAssertEqual(
      resolve(.system, dark: true).editor,
      EditorLook(appearance: .dark, palette: nil, forcesViewAppearance: false))
    XCTAssertEqual(
      resolve(.system, dark: false).editor,
      EditorLook(appearance: .light, palette: nil, forcesViewAppearance: false))
    for theme in [ThemeID.claudeDark, .auroraDark, .harborLight] {
      let palette = theme.palette!
      for systemIsDark in [false, true] {
        XCTAssertEqual(
          resolve(theme, dark: systemIsDark).editor,
          EditorLook(appearance: palette.appearance, palette: .named(palette), forcesViewAppearance: false))
      }
    }
    // Light and Dark show the macOS editor in any app theme (P3), forcing the editor view (A12).
    for theme in ThemeID.allCases {
      for systemIsDark in [false, true] {
        XCTAssertEqual(
          resolve(theme, dark: systemIsDark, .light).editor,
          EditorLook(appearance: .light, palette: nil, forcesViewAppearance: true), "\(theme)")
        XCTAssertEqual(
          resolve(theme, dark: systemIsDark, .dark).editor,
          EditorLook(appearance: .dark, palette: nil, forcesViewAppearance: true), "\(theme)")
      }
    }
  }

  func testWhatRunningProgramsAreTold() {
    // The CSI ? 997 report and COLORFGBG follow the terminal each pane actually shows.
    let cases: [(ThemeID, Bool, Bool)] = [
      (.system, true, true), (.system, false, false),
      (.claudeDark, false, true), (.auroraDark, false, true), (.harborLight, true, false),
    ]
    for (theme, systemIsDark, terminalIsDark) in cases {
      let resolution = resolve(theme, dark: systemIsDark)
      XCTAssertEqual(resolution.terminalIsDark, terminalIsDark, "\(theme), macOS dark \(systemIsDark)")
      XCTAssertEqual(resolution.colorFGBG, terminalIsDark ? "15;0" : "0;15")
    }
  }

  func testEffectiveTerminalIsSwiftTermsOwnWhenUnconfigured() {
    XCTAssertEqual(resolve(.system, dark: true).effectiveTerminal, .swiftTermDefaults)
    XCTAssertEqual(resolve(.harborLight, dark: true).effectiveTerminal, .harborLight)
  }

  func testThemeMenuLabelsAndOrder() {
    XCTAssertEqual(
      ThemeID.allCases.map(\.displayName), ["Corc (default)", "System", "Coral Dark", "Aurora Dark", "Harbor Light"])
    XCTAssertEqual(ThemeID.allCases.map(\.rawValue), ["corc", "system", "claudeDark", "auroraDark", "harborLight"])
  }
}
