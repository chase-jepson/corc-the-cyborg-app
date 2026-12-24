import AppKit

/// Fits a highlighter's output to the editor, whatever theme produced it:
/// - every run gets the editor font (the system monospaced font), keeping bold and italic;
/// - a run without a color gets the style's text color: a named theme's, or the dynamic
///   `NSColor.textColor`, which reads in light and dark;
/// - theme background colors are dropped. The text view paints the system text background, and a
///   per-run background would cover the caret-line tint and fight the selection;
/// - a diff line the theme marked with only a green or red background (xcode's added and removed
///   lines) gets a readable green or red text color instead, so dropping the background keeps the
///   +/- signal.
public enum HighlightNormalizer: Sendable {
  public static func normalized(
    _ highlighted: NSAttributedString, style: EditorStyle
  ) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: highlighted)
    let whole = NSRange(location: 0, length: result.length)
    for (range, color) in diffTints(in: result, appearance: style.appearance) {
      result.addAttribute(.foregroundColor, value: color, range: range)
    }
    result.removeAttribute(.backgroundColor, range: whole)

    let fonts = EditorFontFaces(size: style.fontSize, family: style.fontFamily)
    result.enumerateAttribute(.font, in: whole) { value, range, _ in
      result.addAttribute(.font, value: fonts.face(matching: value as? NSFont), range: range)
    }
    result.addAttribute(.paragraphStyle, value: style.paragraphStyle, range: whole)
    result.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
      guard value == nil else { return }
      result.addAttribute(.foregroundColor, value: style.textColor, range: range)
    }
    return result
  }

  /// The runs whose only diff signal is a green or red background — their text color is colorless
  /// (black, gray, or none) — paired with the text color that carries the signal instead. A run whose
  /// theme already colors the text (github-dark's added lines) keeps its own color.
  private static func diffTints(
    in text: NSAttributedString, appearance: EditorAppearance
  ) -> [(NSRange, NSColor)] {
    var tints: [(NSRange, NSColor)] = []
    let whole = NSRange(location: 0, length: text.length)
    text.enumerateAttributes(in: whole) { attributes, range, _ in
      guard let background = attributes[.backgroundColor] as? NSColor,
        let tint = DiffTint(background: background),
        DiffTint.isColorless(attributes[.foregroundColor] as? NSColor)
      else { return }
      tints.append((range, tint.color(for: appearance)))
    }
    return tints
  }
}

/// The two diff signals a background color can carry, and the text color that carries each one
/// readably (at least 4.5:1) on the system text background of either appearance.
enum DiffTint: Sendable, Equatable {
  case added
  case removed

  /// Green hues read as added and red hues as removed; any other background (a gray formula block)
  /// carries no diff signal.
  init?(background: NSColor) {
    guard let color = background.usingColorSpace(.sRGB), color.saturationComponent >= 0.15 else {
      return nil
    }
    let degrees = color.hueComponent * 360
    switch degrees {
    case 75...165: self = .added
    case 0...20, 330...360: self = .removed
    default: return nil
    }
  }

  func color(for appearance: EditorAppearance) -> NSColor {
    switch (self, appearance) {
    case (.added, .light): NSColor(srgbRed: 0x1A / 255, green: 0x7F / 255, blue: 0x37 / 255, alpha: 1)
    case (.removed, .light): NSColor(srgbRed: 0xCF / 255, green: 0x22 / 255, blue: 0x2E / 255, alpha: 1)
    case (.added, .dark): NSColor(srgbRed: 0x3F / 255, green: 0xB9 / 255, blue: 0x50 / 255, alpha: 1)
    case (.removed, .dark): NSColor(srgbRed: 0xF8 / 255, green: 0x51 / 255, blue: 0x49 / 255, alpha: 1)
    }
  }

  /// No color, or one with no real hue (black, white, gray) — the theme's plain text color.
  static func isColorless(_ color: NSColor?) -> Bool {
    guard let color else { return true }
    guard let rgb = color.usingColorSpace(.sRGB) else { return false }
    return rgb.saturationComponent < 0.1
  }
}

/// The editor font's four faces at one size. A theme marks keywords or comments bold or italic in its
/// own font; the matching face carries that emphasis over into the editor font.
private struct EditorFontFaces {
  let regular: NSFont
  let bold: NSFont
  let italic: NSFont
  let boldItalic: NSFont

  init(size: CGFloat, family: String?) {
    regular = EditorStyle.font(ofSize: size, family: family)
    bold = EditorStyle.font(ofSize: size, weight: .bold, family: family)
    italic = Self.italicFace(of: regular)
    boldItalic = Self.italicFace(of: bold)
  }

  func face(matching font: NSFont?) -> NSFont {
    let traits = font?.fontDescriptor.symbolicTraits ?? []
    switch (traits.contains(.bold), traits.contains(.italic)) {
    case (false, false): return regular
    case (true, false): return bold
    case (false, true): return italic
    case (true, true): return boldItalic
    }
  }

  /// The italic face of `font`, or `font` itself when no monospaced italic face exists — emphasis is
  /// lost before the column alignment is.
  private static func italicFace(of font: NSFont) -> NSFont {
    let traits = font.fontDescriptor.symbolicTraits.union(.italic)
    let descriptor = font.fontDescriptor.withSymbolicTraits(traits)
    guard let italic = NSFont(descriptor: descriptor, size: font.pointSize), italic.isFixedPitch
    else { return font }
    return italic
  }
}
