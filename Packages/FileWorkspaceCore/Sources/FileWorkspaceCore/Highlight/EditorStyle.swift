import AppKit
import ThemeCore
import ThemeCoreAppKit

/// The effective light/dark appearance the editor is drawn in. It picks the syntax theme. Plain text
/// needs no appearance: it uses the dynamic `NSColor.textColor`, which resolves when it is drawn.
public enum EditorAppearance: Sendable, Equatable {
  case light
  case dark

  public var syntaxTheme: SyntaxTheme {
    switch self {
    case .light: .light
    case .dark: .dark
    }
  }

  public init(_ appearance: ThemeAppearance) {
    self = appearance == .dark ? .dark : .light
  }
}

/// A syntax theme as HighlighterSwift theme names, most preferred first. The highlighter uses the first
/// name it can load; if none loads it returns nil and the text falls back to plain.
public struct SyntaxTheme: Sendable, Hashable {
  public let names: [String]

  public init(names: [String]) {
    self.names = names
  }

  // Chosen for contrast against the system text background (WCAG ratio, live token colors only):
  // xcode on white ≥ 5.0 except CSS selectors at 4.4; github-dark on #1E1E1E ≥ 5.4 except headings at
  // 3.6. There is no second-choice theme: if one fails to load, plain `textColor` text reads better
  // than a weaker theme (github light has 3.5; xcode-dusk has most tokens under 4.5).
  public static let light = SyntaxTheme(names: ["xcode"])
  public static let dark = SyntaxTheme(names: ["github-dark"])
}

/// What a highlight is computed for: the appearance (which picks the theme), the editor font size, and
/// a named theme's colors. A highlight result is shown only while the editor's style still equals the
/// style it was computed for — `EditorHighlightController` enforces that.
public struct EditorStyle: Sendable, Equatable {
  /// The editor font size before Settings ▸ Editor changes it (`SettingDefaults.editorFontSize`).
  public static let defaultFontSize: CGFloat = 13

  public let appearance: EditorAppearance
  public let fontSize: CGFloat
  /// The editor font family (Settings ▸ Editor ▸ Font); nil, or a name not installed, is the system
  /// monospaced font.
  public let fontFamily: String?
  /// How many columns (space widths) a tab character draws as (Settings ▸ Editor ▸ Tab size).
  public let tabSize: Int
  /// A named theme's editor colors (themes plan §8); nil draws in the dynamic system colors, as today.
  public let palette: EditorPalette?

  public init(
    appearance: EditorAppearance, fontSize: CGFloat = EditorStyle.defaultFontSize, palette: EditorPalette? = nil,
    fontFamily: String? = nil, tabSize: Int = 4
  ) {
    self.appearance = appearance
    self.fontSize = fontSize
    self.fontFamily = fontFamily
    self.tabSize = max(1, tabSize)
    self.palette = palette
  }

  /// The style for a resolved theme's editor look (`ThemeResolution.editor`).
  public init(
    look: EditorLook, fontSize: CGFloat = EditorStyle.defaultFontSize, fontFamily: String? = nil, tabSize: Int = 4
  ) {
    self.init(
      appearance: EditorAppearance(look.appearance), fontSize: fontSize, palette: look.palette,
      fontFamily: fontFamily, tabSize: tabSize)
  }

  /// The color of text a theme leaves uncolored: the palette's, or the dynamic `NSColor.textColor`.
  public var textColor: NSColor { palette?.text.nsColor ?? .textColor }

  /// The editor font, for highlighted and plain text alike: `family` when it is installed (at `weight`
  /// when that family has the weight), else the system monospaced font. A missing or unknown family is
  /// never an error. Resolved through font descriptors (CoreText), which are safe off the main thread:
  /// the highlight queue calls this from a background task. An unknown family makes AppKit pick some
  /// other font, so the result counts only when its family is the one asked for.
  public static func font(ofSize size: CGFloat, weight: NSFont.Weight = .regular, family: String? = nil) -> NSFont {
    if let family = family?.trimmingCharacters(in: .whitespacesAndNewlines), !family.isEmpty {
      var traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight.rawValue]
      if weight >= .bold { traits[.symbolic] = NSFontDescriptor.SymbolicTraits.bold.rawValue }
      let weighted = NSFontDescriptor(fontAttributes: [.family: family, .traits: traits])
      if let font = NSFont(descriptor: weighted, size: size), font.familyName == family { return font }
      let plain = NSFontDescriptor(fontAttributes: [.family: family])
      if let font = NSFont(descriptor: plain, size: size), font.familyName == family { return font }
    }
    return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
  }

  /// The paragraph style that makes a tab character `tabSize` columns wide in `font`: no custom tab
  /// stops, the default interval set to that many space widths.
  public static func paragraphStyle(tabSize: Int, font: NSFont) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.tabStops = []
    let space = font.advancement(forGlyph: font.glyph(withName: "space")).width
    style.defaultTabInterval = CGFloat(max(1, tabSize)) * (space > 0 ? space : font.pointSize * 0.6)
    return style
  }

  public func with(appearance: EditorAppearance) -> EditorStyle {
    EditorStyle(appearance: appearance, fontSize: fontSize, palette: palette, fontFamily: fontFamily, tabSize: tabSize)
  }

  public func with(look: EditorLook) -> EditorStyle {
    EditorStyle(look: look, fontSize: fontSize, fontFamily: fontFamily, tabSize: tabSize)
  }

  public func with(fontSize: CGFloat) -> EditorStyle {
    EditorStyle(appearance: appearance, fontSize: fontSize, palette: palette, fontFamily: fontFamily, tabSize: tabSize)
  }

  public func with(fontFamily: String?) -> EditorStyle {
    EditorStyle(appearance: appearance, fontSize: fontSize, palette: palette, fontFamily: fontFamily, tabSize: tabSize)
  }

  public func with(tabSize: Int) -> EditorStyle {
    EditorStyle(appearance: appearance, fontSize: fontSize, palette: palette, fontFamily: fontFamily, tabSize: tabSize)
  }

  /// The font this style draws with.
  public var font: NSFont { Self.font(ofSize: fontSize, family: fontFamily) }

  /// The paragraph style this style draws with.
  public var paragraphStyle: NSParagraphStyle { Self.paragraphStyle(tabSize: tabSize, font: font) }
}
