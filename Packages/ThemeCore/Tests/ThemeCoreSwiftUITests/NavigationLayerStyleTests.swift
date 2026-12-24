import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

/// Themes plan A14.1: the navigation layer — the toolbar, both sidebars, popovers — is the system's in
/// every theme. A status color there (the Git panel's error line, the toolbar's Waiting dot) is drawn
/// with `SystemRoleStyle`, which must render exactly what `ThemeRoleStyle` renders under System, in
/// light and dark, whatever theme the window is in. Rendered off screen at 1x (`OffscreenRender`).
@MainActor
final class NavigationLayerStyleTests: XCTestCase {
  private let system = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
  private let namedThemes: [ThemeResolution] = ThemeID.namedVariants.map {
    ThemeResolution.resolve(theme: $0.theme, systemIsDark: $0.systemIsDark, editorOverride: .automatic)
  }

  /// The pixels of `view` at 24 × 12 pt in `appearance` (`OffscreenRender`).
  private func pixels(_ view: some View, _ appearance: NSAppearance.Name) throws -> [[ThemeColor]] {
    try OffscreenRender.srgbPixels(view, size: CGSize(width: 24, height: 12), appearance: appearance)
  }

  /// Every role a view can fill with (the content strip is a modifier; the control tint is never a fill).
  private var roles: [ThemeRole] {
    ThemeRole.allCases.filter { $0 != .contentStrip && $0 != .controlTint }
  }

  func testASystemRoleDrawsSystemsInkInEveryTheme() throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      for role in roles {
        let systemInk = try pixels(Rectangle().fill(ThemeRoleStyle(role)).environment(\.cockpitTheme, system), appearance)
        for theme in namedThemes {
          XCTAssertEqual(
            try pixels(Rectangle().fill(SystemRoleStyle(role)).environment(\.cockpitTheme, theme), appearance),
            systemInk, "\(role) in \(theme.theme) (\(appearance.rawValue))")
        }
      }
    }
  }

  /// The check above must be able to fail: a named theme draws a status color unlike System's.
  func testANamedThemeDrawsItsOwnStatusColor() throws {
    let named = try XCTUnwrap(namedThemes.first)
    XCTAssertNotEqual(
      try pixels(Rectangle().fill(ThemeRoleStyle(.errorText)).environment(\.cockpitTheme, named), .darkAqua),
      try pixels(Rectangle().fill(ThemeRoleStyle(.errorText)).environment(\.cockpitTheme, system), .darkAqua))
  }
}
