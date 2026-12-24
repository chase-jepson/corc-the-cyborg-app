/// Everything one theme means at one moment (A1): the appearance Corc forces, the roles, the
/// terminal and editor looks, and what agents are told. The app only applies it, and resolves again
/// when the setting or the macOS appearance changes.
public struct ThemeResolution: Sendable, Equatable {
  public let theme: ThemeID
  /// Forced on every Corc window; nil follows macOS (System).
  public let forcedAppearance: ThemeAppearance?
  /// The appearance windows end up in.
  public let appearance: ThemeAppearance
  public let roles: RoleTable
  /// nil leaves a pane's SwiftTerm view unconfigured (System in dark mode: today, pixel for pixel).
  public let terminal: TerminalPalette?
  public let editor: EditorLook

  /// The colors a pane's terminal actually shows, configured or not.
  public var effectiveTerminal: TerminalPalette { terminal ?? .swiftTermDefaults }

  /// Whether running programs should treat the terminals as dark (the `CSI ? 997` report).
  public var terminalIsDark: Bool { effectiveTerminal.isDark }

  /// `COLORFGBG` for a process started now: `15;0` on a dark terminal, `0;15` on a light one. Claude
  /// then draws its first frame in the right theme (TH4a evidence).
  public var colorFGBG: String { terminalIsDark ? "15;0" : "0;15" }

  public static func resolve(
    theme: ThemeID, systemIsDark: Bool, editorOverride: EditorOverride
  ) -> ThemeResolution {
    let systemAppearance: ThemeAppearance = systemIsDark ? .dark : .light
    guard let palette = theme.palette(systemIsDark: systemIsDark) else {
      return ThemeResolution(
        theme: theme, forcedAppearance: nil, appearance: systemAppearance, roles: .system,
        terminal: systemIsDark ? nil : .systemLight,
        editor: editorLook(override: editorOverride, automatic: EditorLook(
          appearance: systemAppearance, palette: nil, forcesViewAppearance: false)))
    }
    return ThemeResolution(
      theme: theme, forcedAppearance: theme == .corc ? nil : palette.appearance,
      appearance: palette.appearance,
      roles: .named(palette), terminal: terminalPalette(theme, systemIsDark: systemIsDark),
      editor: editorLook(override: editorOverride, automatic: EditorLook(
        appearance: palette.appearance, palette: .named(palette), forcesViewAppearance: false)))
  }

  private static func editorLook(override: EditorOverride, automatic: EditorLook) -> EditorLook {
    switch override {
    case .automatic: automatic
    case .light: EditorLook(appearance: .light, palette: nil, forcesViewAppearance: true)
    case .dark: EditorLook(appearance: .dark, palette: nil, forcesViewAppearance: true)
    }
  }

  private static func terminalPalette(_ theme: ThemeID, systemIsDark: Bool) -> TerminalPalette? {
    switch theme {
    case .system: nil
    case .corc: systemIsDark ? .corcDark : .corcLight
    case .claudeDark: .claudeDark
    case .auroraDark: .auroraDark
    case .harborLight: .harborLight
    }
  }
}
