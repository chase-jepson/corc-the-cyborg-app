/// The editor's colors in a named theme (plan §8). System has none: the editor keeps its dynamic system
/// colors. The syntax theme follows the look's appearance, as today (`xcode` light, `github-dark` dark).
public struct EditorPalette: Sendable, Equatable {
  public let background: ThemeColor
  public let text: ThemeColor
  public let gutterBackground: ThemeColor
  public let gutterText: ThemeColor
  /// The caret line's number.
  public let gutterCurrentText: ThemeColor
  public let caret: ThemeColor
  /// Opaque: accent at 35 % on the background, the same as the terminal selection.
  public let selection: ThemeColor
  /// The caret line's tint, painted over the background.
  public let currentLine: ThemeColor

  public static func named(_ palette: UseAIPalette) -> EditorPalette {
    EditorPalette(
      background: palette.bg, text: palette.text, gutterBackground: palette.bg, gutterText: palette.muted,
      gutterCurrentText: palette.text, caret: palette.accent,
      selection: palette.accent.opacity(0.35).composited(over: palette.bg),
      currentLine: palette.text.opacity(0.06))
  }
}

/// Settings ▸ Editor ▸ Theme (P3): Automatic follows the app theme; Light and Dark show the macOS light
/// or dark editor, whatever the app theme is.
public enum EditorOverride: String, CaseIterable, Sendable {
  case automatic
  case light
  case dark
}

/// How the editor draws: its appearance (which picks the syntax theme), the named theme's palette or
/// nil for system colors, and whether the editor view forces that appearance on itself (Light/Dark, A12
/// of the Settings plan — the rest of the window may differ).
public struct EditorLook: Sendable, Equatable {
  public let appearance: ThemeAppearance
  public let palette: EditorPalette?
  public let forcesViewAppearance: Bool

  public init(appearance: ThemeAppearance, palette: EditorPalette?, forcesViewAppearance: Bool) {
    self.appearance = appearance
    self.palette = palette
    self.forcesViewAppearance = forcesViewAppearance
  }
}
