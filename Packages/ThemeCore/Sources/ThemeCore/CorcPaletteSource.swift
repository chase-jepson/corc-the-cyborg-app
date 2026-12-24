import Foundation

/// How a Corc token was made from its source color in the vendored avatar SVG (plan §4.9, A13). The
/// step is recorded next to the token so a test can redo it: `ThemeCore` never holds a color that
/// the SVG does not explain.
public enum CorcStep: Sendable, Equatable {
  /// The SVG color as is.
  case none
  /// Mixed toward white or black by a fraction of the way.
  case mixWhite(Double)
  case mixBlack(Double)
  /// HSL lightness raised or lowered by a fraction of the way to 1 or 0; hue and saturation stay.
  case lighten(Double)
  case darken(Double)

  /// The source color after the step, each channel rounded to 8 bits.
  public func apply(to color: ThemeColor) -> ThemeColor {
    switch self {
    case .none: return color
    case .mixWhite(let fraction): return Self.mix(color, toward: 1, fraction)
    case .mixBlack(let fraction): return Self.mix(color, toward: 0, fraction)
    case .lighten(let fraction): return Self.lightness(color) { $0 + (1 - $0) * fraction }
    case .darken(let fraction): return Self.lightness(color) { $0 * (1 - fraction) }
    }
  }

  private static func byte(_ value: Double) -> Double { (min(max(value, 0), 1) * 255).rounded() / 255 }

  private static func mix(_ color: ThemeColor, toward end: Double, _ fraction: Double) -> ThemeColor {
    func channel(_ value: Double) -> Double { byte(value + (end - value) * fraction) }
    return ThemeColor(red: channel(color.red), green: channel(color.green), blue: channel(color.blue))
  }

  private static func lightness(_ color: ThemeColor, _ change: (Double) -> Double) -> ThemeColor {
    let high = max(color.red, color.green, color.blue)
    let low = min(color.red, color.green, color.blue)
    let light = (high + low) / 2
    let spread = high - low
    let saturation = spread == 0 ? 0 : spread / (1 - abs(2 * light - 1))
    var hue = 0.0
    if spread > 0 {
      switch high {
      case color.red: hue = ((color.green - color.blue) / spread).truncatingRemainder(dividingBy: 6)
      case color.green: hue = (color.blue - color.red) / spread + 2
      default: hue = (color.red - color.green) / spread + 4
      }
      if hue < 0 { hue += 6 }
    }
    let newLight = change(light)
    let chroma = (1 - abs(2 * newLight - 1)) * saturation
    let second = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
    let offset = newLight - chroma / 2
    let (r, g, b): (Double, Double, Double)
    switch Int(hue) {
    case 0: (r, g, b) = (chroma, second, 0)
    case 1: (r, g, b) = (second, chroma, 0)
    case 2: (r, g, b) = (0, chroma, second)
    case 3: (r, g, b) = (0, second, chroma)
    case 4: (r, g, b) = (second, 0, chroma)
    default: (r, g, b) = (chroma, 0, second)
    }
    return ThemeColor(red: byte(r + offset), green: byte(g + offset), blue: byte(b + offset))
  }
}

/// One Corc palette token: its final color, the SVG color it comes from, the recorded step between
/// them, and why. `hex` and `source` are six hex digits, no `#`.
public struct CorcToken: Sendable, Equatable {
  public let name: String
  public let hex: String
  public let source: String
  public let step: CorcStep
  public let reason: String

  public init(_ name: String, _ hex: String, from source: String, _ step: CorcStep, _ reason: String) {
    self.name = name
    self.hex = hex
    self.source = source
    self.step = step
    self.reason = reason
  }

  public var color: ThemeColor { ThemeColor(hex: hex) }
}

/// The Corc theme's two palettes, token by token. Every token traces to a color in the vendored
/// `corc-vector.svg` (`CorcPaletteSourceTests` reads the SVG and redoes each step). The avatar has no
/// blue, magenta or bright red, so ANSI 4, 5 and 1 are slate and rose tints, not saturated hues.
public enum CorcPaletteSource {

  /// The dark palette: 13 UseAI roles, then ANSI 0-15.
  public static let dark: [CorcToken] = [
    CorcToken("bg", "1b0f0a", from: "1b0f0a", .none, "the avatar outline ink, as is"),
    CorcToken("card", "2b201b", from: "1b0f0a", .mixWhite(0.07), "raised surface, a step off the ink"),
    CorcToken("cardBorder", "3d332f", from: "1b0f0a", .mixWhite(0.15), "hairline on the card"),
    CorcToken("text", "f8e7ca", from: "f8e7ca", .none, "the avatar face cream, as is"),
    CorcToken("muted", "a19683", from: "f8e7ca", .mixBlack(0.35), "secondary text, 4.5:1 on the card and the subtle fills"),
    CorcToken("accent", "9fa156", from: "9fa156", .none, "the avatar body olive, as is"),
    CorcToken("ok", "bdbf87", from: "9fa156", .lighten(0.3), "lighter olive so success reads apart from the accent"),
    CorcToken("warning", "cb8c68", from: "693d24", .lighten(0.45), "the avatar brown, lifted to an amber for 4.5:1 text"),
    CorcToken("critical", "b77e78", from: "b77e78", .none, "the avatar rose, as is (the only red in the SVG)"),
    CorcToken("track", "493f3b", from: "1b0f0a", .mixWhite(0.2), "empty bar track"),
    CorcToken("overlay", "1b0f0a", from: "1b0f0a", .none, "ink at 92 % (alpha is set in the palette)"),
    CorcToken("accentContrast", "1b0f0a", from: "1b0f0a", .none, "ink on the olive fill"),
    CorcToken("criticalText", "c08d88", from: "b77e78", .lighten(0.12), "rose lifted for 4.5:1 error text"),
    CorcToken("ansi0", "493f3b", from: "1b0f0a", .mixWhite(0.2), "ANSI 0"),
    CorcToken("ansi1", "bb6d40", from: "693d24", .lighten(0.3), "red: the avatar brown, lifted"),
    CorcToken("ansi2", "9fa156", from: "9fa156", .none, "green: the avatar olive"),
    CorcToken("ansi3", "ebba67", from: "f8e7ca", .darken(0.25), "yellow: the avatar cream, darkened to gold"),
    CorcToken("ansi4", "807f87", from: "5b5a64", .mixWhite(0.225), "blue: slate, the only cool color in the SVG"),
    CorcToken("ansi5", "c08d88", from: "b77e78", .lighten(0.12), "magenta: the avatar rose"),
    CorcToken("ansi6", "77bcc3", from: "99f2fb", .mixBlack(0.225), "cyan: the avatar glow"),
    CorcToken("ansi7", "dfd0b6", from: "f8e7ca", .mixBlack(0.1), "ANSI 7"),
    CorcToken("ansi8", "a19683", from: "f8e7ca", .mixBlack(0.35), "bright black, the muted gray"),
    CorcToken("ansi9", "d09676", from: "693d24", .lighten(0.5), "red: the avatar brown, lifted, brighter"),
    CorcToken("ansi10", "bdbf87", from: "9fa156", .lighten(0.3), "green: the avatar olive, brighter"),
    CorcToken("ansi11", "f3d5a2", from: "f8e7ca", .darken(0.1), "yellow: the avatar cream, darkened to gold, brighter"),
    CorcToken("ansi12", "a3a2aa", from: "777680", .lighten(0.325), "blue: slate, the only cool color in the SVG, brighter"),
    CorcToken("ansi13", "d4b2ae", from: "b77e78", .lighten(0.4), "magenta: the avatar rose, brighter"),
    CorcToken("ansi14", "99f2fb", from: "99f2fb", .none, "cyan: the avatar glow, brighter"),
    CorcToken("ansi15", "f8e7ca", from: "f8e7ca", .none, "bright white, the cream as is"),
  ]

  /// The light palette: 13 UseAI roles, then ANSI 0-15.
  public static let light: [CorcToken] = [
    CorcToken("bg", "fcf5ea", from: "f8e7ca", .mixWhite(0.6), "the avatar cream, paled"),
    CorcToken("card", "faefdd", from: "f8e7ca", .mixWhite(0.35), "raised surface, cream paled less"),
    CorcToken("cardBorder", "e6d2b2", from: "e6d2b2", .none, "the avatar tan, as is"),
    CorcToken("text", "1b0f0a", from: "1b0f0a", .none, "the avatar ink, as is"),
    CorcToken("muted", "6b6360", from: "1b0f0a", .mixWhite(0.35), "secondary text, 4.5:1 on the card and the subtle fills"),
    CorcToken("accent", "5f6134", from: "9fa156", .darken(0.4), "olive darkened for 4.5:1 text on the cream"),
    CorcToken("ok", "484827", from: "9fa156", .darken(0.55), "darker olive so success reads apart from the accent"),
    CorcToken("warning", "693d24", from: "693d24", .none, "the avatar brown, as is"),
    CorcToken("critical", "77453f", from: "b77e78", .darken(0.4), "rose darkened for fills and text"),
    CorcToken("track", "e6d2b2", from: "e6d2b2", .none, "empty bar track"),
    CorcToken("overlay", "fcf5ea", from: "f8e7ca", .mixWhite(0.6), "cream at 90 % (alpha is set in the palette)"),
    CorcToken("accentContrast", "fefdfe", from: "fefdfe", .none, "near-white from the SVG, on the olive fill"),
    CorcToken("criticalText", "6d3f3a", from: "b77e78", .darken(0.45), "rose darkened for 4.5:1 error text"),
    CorcToken("ansi0", "1b0f0a", from: "1b0f0a", .none, "ANSI 0"),
    CorcToken("ansi1", "844d2d", from: "693d24", .lighten(0.1), "red: the avatar brown, lifted"),
    CorcToken("ansi2", "50512b", from: "9fa156", .darken(0.5), "green: the avatar olive"),
    CorcToken("ansi3", "8b5f12", from: "f8e7ca", .darken(0.65), "yellow: the avatar cream, darkened to gold"),
    CorcToken("ansi4", "5b5a64", from: "5b5a64", .none, "blue: slate, the only cool color in the SVG"),
    CorcToken("ansi5", "8a504a", from: "b77e78", .darken(0.3), "magenta: the avatar rose"),
    CorcToken("ansi6", "045961", from: "99f2fb", .darken(0.75), "cyan: the avatar glow"),
    CorcToken("ansi7", "5f5753", from: "1b0f0a", .mixWhite(0.3), "ANSI 7"),
    CorcToken("ansi8", "766f6c", from: "1b0f0a", .mixWhite(0.4), "bright black, gray"),
    CorcToken("ansi9", "844d2d", from: "693d24", .lighten(0.1), "red: the avatar brown, lifted, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi10", "50512b", from: "9fa156", .darken(0.5), "green: the avatar olive, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi11", "8b5f12", from: "f8e7ca", .darken(0.65), "yellow: the avatar cream, darkened to gold, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi12", "5b5a64", from: "5b5a64", .none, "blue: slate, the only cool color in the SVG, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi13", "8a504a", from: "b77e78", .darken(0.3), "magenta: the avatar rose, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi14", "045961", from: "99f2fb", .darken(0.75), "cyan: the avatar glow, bright = normal (the cream page needs the contrast)"),
    CorcToken("ansi15", "3d332f", from: "1b0f0a", .mixWhite(0.15), "bright white stays dark on purpose"),
  ]

  /// Where a source color sits in `corc-vector.svg`, so a person can judge it: the id of the element or
  /// gradient that holds it, or nil for a fill many paths share (`CorcPaletteSourceTests` checks the id
  /// is in the SVG).
  public struct SourceNote: Sendable, Equatable {
    public let svgID: String?
    public let text: String
  }

  public static let sourceNotes: [String: SourceNote] = [
    "1b0f0a": SourceNote(svgID: nil, text: "the outline ink, 28 fills, 1 gradient stop and 1 stroke"),
    "f8e7ca": SourceNote(svgID: nil, text: "the face cream, the fill of 14 paths"),
    "9fa156": SourceNote(svgID: nil, text: "the body olive, the fill of 28 paths"),
    "693d24": SourceNote(svgID: "paint-0009", text: "the end stop of the brown gradient"),
    "b77e78": SourceNote(svgID: "tongue-skin", text: "the tongue's skin, the only red-hued fill"),
    "99f2fb": SourceNote(svgID: "paint-0012", text: "the glow, a radial gradient stop"),
    "5b5a64": SourceNote(svgID: "paint-0015", text: "the cyborg slate, a gradient stop"),
    "777680": SourceNote(svgID: "shoulder-shell-world-light", text: "the lighter slate, the shoulder shell's stop"),
    "e6d2b2": SourceNote(svgID: "paint-0004", text: "the tan belly shade, a gradient stop"),
    "fefdfe": SourceNote(svgID: "paint-0051", text: "a near-white highlight stop"),
  ]

  public static func tokens(_ appearance: ThemeAppearance) -> [CorcToken] {
    appearance == .dark ? dark : light
  }

  static func color(_ name: String, _ tokens: [CorcToken]) -> ThemeColor {
    guard let token = tokens.first(where: { $0.name == name }) else {
      preconditionFailure("no Corc token named \(name)")
    }
    return token.color
  }

  static func ansi(_ tokens: [CorcToken]) -> [String] {
    (0..<16).map { index in
      guard let token = tokens.first(where: { $0.name == "ansi\(index)" }) else {
        preconditionFailure("no Corc token named ansi\(index)")
      }
      return token.hex
    }
  }
}
