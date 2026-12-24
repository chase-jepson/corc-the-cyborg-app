/// One UseAI theme: its 12 roles exactly as UseAI's source defines them (frontend/style.css `:root`
/// and frontend/main.js `THEMES`; `useai-palettes.json` is extracted from there and pins these values),
/// plus the appearance it forces and the one text color Corc derives from it.
public struct UseAIPalette: Sendable, Equatable {
  public let appearance: ThemeAppearance
  /// Window background.
  public let bg: ThemeColor
  /// Raised surfaces.
  public let card: ThemeColor
  public let cardBorder: ThemeColor
  public let text: ThemeColor
  /// Secondary text.
  public let muted: ThemeColor
  public let accent: ThemeColor
  /// Usage bars and success.
  public let ok: ThemeColor
  public let warning: ThemeColor
  public let critical: ThemeColor
  /// An empty bar's track.
  public let track: ThemeColor
  /// A scrim. No Corc surface uses one today; kept so the palette is complete.
  public let overlay: ThemeColor
  /// Text on an accent fill.
  public let accentContrast: ThemeColor
  /// Error text. Owner ruling Q1 (2026-09-30): UseAI's critical red reads below 4.5:1 on a card in the
  /// two dark themes (4.30 and 4.12), so error text uses a slightly lighter red; bars and fills keep
  /// UseAI's red. Harbor Light's red passes, so its text color is UseAI's own.
  public let criticalText: ThemeColor

  public static let claudeDark = UseAIPalette(
    appearance: .dark,
    bg: ThemeColor(hex: "16161a"), card: ThemeColor(hex: "1f1f24"), cardBorder: ThemeColor(hex: "2c2c33"),
    text: ThemeColor(hex: "e8e6e3"), muted: ThemeColor(hex: "8b8b93"), accent: ThemeColor(hex: "d97757"),
    ok: ThemeColor(hex: "5b8def"), warning: ThemeColor(hex: "e5a63c"), critical: ThemeColor(hex: "e05252"),
    track: ThemeColor(hex: "33333b"), overlay: ThemeColor(css: "rgba(10, 10, 12, 0.92)")!,
    accentContrast: ThemeColor(hex: "1b1b1f"),
    criticalText: ThemeColor(hex: "e46868"))

  public static let auroraDark = UseAIPalette(
    appearance: .dark,
    bg: ThemeColor(hex: "0d0f17"), card: ThemeColor(hex: "21242c"),
    cardBorder: ThemeColor(css: "rgba(255,255,255,0.09)")!,
    text: ThemeColor(hex: "f1f3f8"), muted: ThemeColor(hex: "8890a5"), accent: ThemeColor(hex: "ff7a1a"),
    ok: ThemeColor(hex: "4dffbb"), warning: ThemeColor(hex: "f5a124"), critical: ThemeColor(hex: "ef4444"),
    track: ThemeColor(hex: "2a2e38"), overlay: ThemeColor(css: "rgba(13,15,23,0.92)")!,
    accentContrast: ThemeColor(hex: "0d0f17"),
    criticalText: ThemeColor(hex: "f05454"))

  public static let harborLight = UseAIPalette(
    appearance: .light,
    bg: ThemeColor(hex: "f7f8fb"), card: ThemeColor(hex: "eef1f6"),
    cardBorder: ThemeColor(css: "rgba(16,28,56,0.12)")!,
    text: ThemeColor(hex: "0f1a33"), muted: ThemeColor(hex: "4b5875"), accent: ThemeColor(hex: "1e3a8a"),
    ok: ThemeColor(hex: "1f5d3a"), warning: ThemeColor(hex: "9a5210"), critical: ThemeColor(hex: "b91c1c"),
    track: ThemeColor(hex: "d5dbe6"), overlay: ThemeColor(css: "rgba(255,255,255,0.9)")!,
    accentContrast: ThemeColor(hex: "ffffff"),
    criticalText: ThemeColor(hex: "b91c1c"))

  /// Corc's two palettes (plan §4.9). Not UseAI's: `CorcPaletteSource` records each token's SVG source.
  public static let corcDark = corc(.dark, overlayAlpha: 0.92)
  public static let corcLight = corc(.light, overlayAlpha: 0.9)

  private static func corc(_ appearance: ThemeAppearance, overlayAlpha: Double) -> UseAIPalette {
    let tokens = CorcPaletteSource.tokens(appearance)
    func color(_ name: String) -> ThemeColor { CorcPaletteSource.color(name, tokens) }
    return UseAIPalette(
      appearance: appearance,
      bg: color("bg"), card: color("card"), cardBorder: color("cardBorder"),
      text: color("text"), muted: color("muted"), accent: color("accent"),
      ok: color("ok"), warning: color("warning"), critical: color("critical"),
      track: color("track"), overlay: color("overlay").opacity(overlayAlpha),
      accentContrast: color("accentContrast"), criticalText: color("criticalText"))
  }
}
