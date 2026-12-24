import AppKit
import SwiftUI
import ThemeCoreSwiftUI

/// The cockpit's one type scale and its two surfaces. Views take their fonts and fills from here
/// instead of each choosing its own — five text sizes and five fills read as clutter.
enum CockpitStyle {
  // MARK: Type

  /// Rows and controls.
  static let row: Font = .body
  /// Secondary facts beside a row or control. Pair with `.secondary`.
  static let metadata: Font = .subheadline
  /// A pane's or a list's section title. Pair with `.secondary`.
  static let sectionHeader: Font = .subheadline.weight(.semibold)
  /// Non-interactive fine print only (counts, hints) — never a label for something clickable. The
  /// smallest size: no `.caption2` (`TypeScaleSourceTests`). Compact controls (buttons, checkboxes)
  /// take `.controlSize(.small)`, never a font.
  static let finePrint: Font = .caption
  /// The Git panel's diff: its text, its path and its hunk line numbers. Dense, because the sidebar is
  /// narrow; the editor is where code is read at full size.
  static let diff: Font = .system(.caption, design: .monospaced)

  // MARK: Surfaces

  /// Content sits on the window's own background (the theme's background in a named theme).
  static let surface = ThemeRoleStyle(.windowBackground)
  /// A line between regions or cells.
  static let separator = ThemeRoleStyle(.separator)
  // The one raised step — pane titles, session cell headers, the editor tab strip, the find bar — is
  // the `cockpitStrip()` modifier: exactly `.bar` under System, the theme's card color otherwise (A4).
}
