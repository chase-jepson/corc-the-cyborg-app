import Foundation

/// An sRGB color with alpha, each channel 0...1 — the one color type every palette uses. Contrast
/// follows WCAG 2.x: relative luminance of opaque colors, so a translucent color is composited over its
/// surface first.
public struct ThemeColor: Sendable, Hashable {
  public let red: Double
  public let green: Double
  public let blue: Double
  public let alpha: Double

  public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
    self.red = red
    self.green = green
    self.blue = blue
    self.alpha = alpha
  }

  /// `"#rrggbb"` or `"rrggbb"`. For palette literals: an invalid literal is a programming error.
  public init(hex: String) {
    guard let color = ThemeColor(css: hex.hasPrefix("#") ? hex : "#" + hex) else {
      preconditionFailure("not a hex color: \(hex)")
    }
    self = color
  }

  /// A CSS color as UseAI writes them: `#rrggbb`, `#rgb`, `rgb(r, g, b)` or `rgba(r, g, b, a)`.
  public init?(css: String) {
    let text = css.trimmingCharacters(in: .whitespaces).lowercased()
    if text.hasPrefix("#") {
      var digits = String(text.dropFirst())
      if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
      guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
      self.init(
        red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255)
      return
    }
    guard let open = text.firstIndex(of: "("), text.hasSuffix(")"),
      ["rgb", "rgba"].contains(String(text[..<open]))
    else { return nil }
    let parts = text[text.index(after: open)..<text.index(before: text.endIndex)]
      .split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 3 || parts.count == 4, parts.allSatisfy({ $0 != nil }) else { return nil }
    let values = parts.map { $0! }
    guard values[0...2].allSatisfy({ (0...255).contains($0) }) else { return nil }
    let alpha = values.count == 4 ? values[3] : 1
    guard (0...1).contains(alpha) else { return nil }
    self.init(red: values[0] / 255, green: values[1] / 255, blue: values[2] / 255, alpha: alpha)
  }

  /// `#rrggbb` of the color channels (alpha is not written).
  public var hex: String {
    "#" + [red, green, blue].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
  }

  /// The same color at `opacity` times its alpha.
  public func opacity(_ opacity: Double) -> ThemeColor {
    ThemeColor(red: red, green: green, blue: blue, alpha: alpha * opacity)
  }

  /// This color painted over `surface` (source-over). Opaque when `surface` is.
  public func composited(over surface: ThemeColor) -> ThemeColor {
    // Exactly 1 over an opaque surface (no rounding drift), so the result can be measured.
    let outAlpha = surface.alpha == 1 ? 1 : alpha + surface.alpha * (1 - alpha)
    guard outAlpha > 0 else { return ThemeColor(red: 0, green: 0, blue: 0, alpha: 0) }
    func channel(_ top: Double, _ bottom: Double) -> Double {
      (top * alpha + bottom * surface.alpha * (1 - alpha)) / outAlpha
    }
    return ThemeColor(
      red: channel(red, surface.red), green: channel(green, surface.green), blue: channel(blue, surface.blue),
      alpha: outAlpha)
  }

  /// WCAG relative luminance of the color channels.
  public var relativeLuminance: Double {
    func linear(_ value: Double) -> Double {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  /// Luma, 0...1, exactly as Claude Code's "auto" theme weighs the terminal background it reads back:
  /// Rec. 709 weights on the reported (gamma-encoded) channels — `0.2126 r + 0.7152 g + 0.0722 b` in
  /// Claude Code 2.1.285's classifier; above 0.5 is light (`docs/evidence/claude-theme-probe-2026-09-30.md`).
  public var luma: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }

  /// Whether a terminal with this background reads as light (Claude's rule).
  public var isLight: Bool { luma > 0.5 }

  /// WCAG contrast ratio, 1...21. Both colors must be opaque: composite translucent ones first.
  public static func contrast(_ first: ThemeColor, _ second: ThemeColor) -> Double {
    precondition(first.alpha == 1 && second.alpha == 1, "composite translucent colors before measuring")
    let (a, b) = (first.relativeLuminance, second.relativeLuminance)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }
}
