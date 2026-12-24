/// A terminal pane's colors (plan §7, §17 A1/A6). A nil caret or selection keeps SwiftTerm's own
/// (a caret in the system's `selectedControlColor`; a cyan selection with black text).
public struct TerminalPalette: Sendable, Equatable {
  public let foreground: ThemeColor
  public let background: ThemeColor
  public let caret: ThemeColor?
  /// The glyph under a block caret; nil draws it in the foreground color.
  public let caretText: ThemeColor?
  public let selectionBackground: ThemeColor?
  public let selectionForeground: ThemeColor?
  /// ANSI 0–15: black, red, green, yellow, blue, magenta, cyan, white, then the bright eight.
  public let ansi: [ThemeColor]

  public init(
    foreground: ThemeColor, background: ThemeColor, caret: ThemeColor?, caretText: ThemeColor?,
    selectionBackground: ThemeColor?, selectionForeground: ThemeColor?, ansi: [ThemeColor]
  ) {
    precondition(ansi.count == 16, "a terminal palette has 16 ANSI colors")
    self.foreground = foreground
    self.background = background
    self.caret = caret
    self.caretText = caretText
    self.selectionBackground = selectionBackground
    self.selectionForeground = selectionForeground
    self.ansi = ansi
  }

  /// Whether programs should treat this terminal as dark (Claude's rule on the background).
  public var isDark: Bool { !background.isLight }

  /// SwiftTerm 1.18.0's own colors, which a System-dark pane keeps untouched (today's look): grey
  /// `8a3d` text on black, a cyan `#00A6B2` selection with black text, Terminal.app's ANSI colors.
  /// Used to measure and classify; the app never applies it (it leaves the view unconfigured).
  public static let swiftTermDefaults = TerminalPalette(
    foreground: ThemeColor(red: 0x8A3D / 65535.0, green: 0x8A3D / 65535.0, blue: 0x8A3D / 65535.0),
    background: ThemeColor(hex: "000000"),
    caret: nil, caretText: nil,
    selectionBackground: ThemeColor(red: 0, green: 166 / 255.0, blue: 178 / 255.0),
    selectionForeground: ThemeColor(hex: "000000"),
    ansi: [
      "000000", "c23621", "25bc24", "adad27", "492ee1", "d338d3", "33bbc8", "cbcccd",
      "818383", "fc391f", "31e722", "eaec23", "5833ff", "f935f8", "14f0f0", "e9ebeb",
    ].map(ThemeColor.init(hex:)))

  /// SwiftTerm's own caret, `NSColor.selectedControlColor`, as it resolved in each appearance
  /// (measured 2026-09-30 in a process with no accent color; with a blue accent the light one is about
  /// #b3d7ff, 1.49:1 on white). System dark keeps it — today's look, 3.82:1 on black.
  public static func swiftTermCaret(isDark: Bool) -> ThemeColor {
    ThemeColor(hex: isDark ? "696969" : "e0e0e0")
  }

  /// System in light mode (A1): near-black on white with an ANSI set readable on white, and a near-black
  /// block caret with white text under it — SwiftTerm's own caret (`selectedControlColor`) resolves to
  /// #e0e0e0 in light mode, 1.3:1 on white. SwiftTerm's cyan selection with black text (7.1:1) stays.
  public static let systemLight = TerminalPalette(
    foreground: ThemeColor(hex: "1d1d1f"),
    background: ThemeColor(hex: "ffffff"),
    caret: ThemeColor(hex: "1d1d1f"), caretText: ThemeColor(hex: "ffffff"),
    selectionBackground: nil, selectionForeground: nil,
    ansi: [
      "1d1d1f", "b3261e", "1a7f37", "8a5a00", "0a50c8", "9a2da6", "0e6f8a", "5e5e66",
      "6e6e73", "d1242f", "17803a", "8c6200", "0969da", "8250df", "1b7c83", "3a3a3c",
    ].map(ThemeColor.init(hex:)))

  /// A named theme's terminal: UseAI's bg and text, the accent caret with accent-contrast text under it
  /// (A6), a selection of accent at 35 % on the background with the theme's text, and `ansi`.
  static func named(_ palette: UseAIPalette, ansi: [String]) -> TerminalPalette {
    TerminalPalette(
      foreground: palette.text, background: palette.bg,
      caret: palette.accent, caretText: palette.accentContrast,
      selectionBackground: palette.accent.opacity(0.35).composited(over: palette.bg),
      selectionForeground: palette.text,
      ansi: ansi.map(ThemeColor.init(hex:)))
  }

  public static let claudeDark = named(
    .claudeDark,
    ansi: [
      "33333b", "e05252", "8cc265", "e5a63c", "5b8def", "c678dd", "56b6c2", "c8c6c3",
      "8b8b93", "f07070", "a8d88a", "f2c46d", "82aaf5", "d99ae8", "7ccfd9", "e8e6e3",
    ])

  public static let auroraDark = named(
    .auroraDark,
    ansi: [
      "2a2e38", "ef4444", "4dffbb", "f5a124", "5b9bff", "c77dff", "38d6e0", "c9cedb",
      "8890a5", "ff6b6b", "8dffd0", "ffc15e", "8ab8ff", "dba6ff", "7ce8ef", "f1f3f8",
    ])

  /// Its "white" (7, 15) is dark on purpose, so a program that prints white stays readable.
  public static let harborLight = named(
    .harborLight,
    ansi: [
      "0f1a33", "b91c1c", "1f5d3a", "9a5210", "1e3a8a", "7e22ce", "0e7490", "4b5875",
      "5c6784", "dc2626", "15803d", "a16207", "2563eb", "9333ea", "0a7690", "1f2a44",
    ])

  /// Corc's terminals: the Corc palette's own text, background and accent caret, and ANSI colors
  /// from the same SVG-traced tokens (`CorcPaletteSource`).
  public static let corcDark = named(
    .corcDark, ansi: CorcPaletteSource.ansi(CorcPaletteSource.dark))
  public static let corcLight = named(
    .corcLight, ansi: CorcPaletteSource.ansi(CorcPaletteSource.light))
}
