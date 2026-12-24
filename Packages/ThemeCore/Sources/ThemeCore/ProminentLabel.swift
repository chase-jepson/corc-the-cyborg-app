/// The label of a window's one prominent (tinted) primary action: the toolbar's New Session button.
///
/// QA F1 (2026-09-30): macOS draws that label white on the tint, 1.66:1 on Graphite in light mode. The
/// label keeps macOS's white wherever white reaches `whiteMinimum` on the tint, and turns dark below it;
/// dark then reads at 4.6:1 or better, because white and black split the contrast range.
///
/// Measured on the plain tint. Liquid Glass lightens the fill, which lowers white's contrast (on screen:
/// Graphite light 2.89 → 1.66, Coral Dark 3.12 → 2.45, Aurora Dark 3.01 → 2.50) and only raises a dark
/// label's. The glass could not be drawn off screen, so white's contrast on it is not measured here.
public enum ProminentLabel {
  /// White stays where it reaches this on the tint. The strict 4.5:1 ships (orchestrator, 2026-09-30):
  /// every macOS 27 accent, Coral Dark and Aurora Dark turn dark; Harbor Light keeps white. At 3:1
  /// white would stay on the glass at about 2.5:1 in Coral Dark and Aurora Dark (QA F1 unfixed there).
  /// The alternative, `ContrastPair.graphic` (3:1), keeps macOS's white on blue, purple, pink, red,
  /// Graphite dark and every named theme.
  public static let whiteMinimum: Double = ContrastPair.text

  public static let dark = ThemeColor(hex: "000000")
  public static let light = ThemeColor(hex: "ffffff")

  /// `light` where it reaches `whiteMinimum` on `fill` (the tint the button draws with), else `dark` (a
  /// theme's text-on-accent, or black), unless that reads worse than white.
  public static func ink(
    on fill: ThemeColor, dark: ThemeColor = dark, whiteMinimum: Double = whiteMinimum
  ) -> ThemeColor {
    let white = ThemeColor.contrast(light, fill)
    return white >= whiteMinimum || white >= ThemeColor.contrast(dark, fill) ? light : dark
  }

  /// The contrast `label` must keep on the tint: `whiteMinimum` for white, the text bar for dark.
  public static func minimum(for label: ThemeColor, whiteMinimum: Double = whiteMinimum) -> Double {
    label == light ? whiteMinimum : ContrastPair.text
  }
}
