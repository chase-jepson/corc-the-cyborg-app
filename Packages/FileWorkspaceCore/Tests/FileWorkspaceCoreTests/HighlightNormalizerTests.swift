import XCTest

@testable import FileWorkspaceCore

/// HighlighterSwift styles runs in Courier 14 pt (its default) and copies CSS `background-color`
/// into `.backgroundColor`. The normalizer must remove both traces of the theme's own page styling.
final class HighlightNormalizerTests: XCTestCase {
  private let editorFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
  private let light = EditorStyle(appearance: .light)
  private let dark = EditorStyle(appearance: .dark)

  private func courier(_ name: String = "Courier") throws -> NSFont {
    try XCTUnwrap(NSFont(name: name, size: 14), "\(name) is a stock macOS font")
  }

  func testThemeBackgroundColorsAreDropped() {
    let highlighted = NSMutableAttributedString(string: "+added\n-removed")
    highlighted.addAttribute(
      .backgroundColor, value: NSColor.green, range: NSRange(location: 0, length: 6))
    highlighted.addAttribute(
      .backgroundColor, value: NSColor.red, range: NSRange(location: 7, length: 8))

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    var backgrounds: [NSColor] = []
    normalized.enumerateAttribute(
      .backgroundColor, in: NSRange(location: 0, length: normalized.length)
    ) { value, _, _ in
      if let color = value as? NSColor { backgrounds.append(color) }
    }
    XCTAssertEqual(backgrounds, [])
  }

  func testEveryRunUsesTheSystemMonospacedFont() throws {
    let highlighted = NSMutableAttributedString(
      string: "let x", attributes: [.font: try courier()])
    highlighted.append(NSAttributedString(string: " = 1"))

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    for index in [0, 4, 6] {
      XCTAssertEqual(
        normalized.attribute(.font, at: index, effectiveRange: nil) as? NSFont, editorFont,
        "character \(index)")
    }
  }

  func testABoldThemeRunStaysBoldInTheEditorFont() throws {
    let highlighted = NSAttributedString(
      string: "func", attributes: [.font: try courier("Courier-Bold")])

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    let font = try XCTUnwrap(normalized.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    XCTAssertEqual(font, NSFont.monospacedSystemFont(ofSize: 13, weight: .bold))
    XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
  }

  func testAnItalicThemeRunStaysItalicInTheEditorFont() throws {
    let highlighted = NSAttributedString(
      string: "// note", attributes: [.font: try courier("Courier-Oblique")])

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    let font = try XCTUnwrap(normalized.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
    XCTAssertEqual(font.familyName, editorFont.familyName)
    XCTAssertEqual(font.pointSize, 13)
    XCTAssertTrue(font.isFixedPitch)
    XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.italic))
  }

  func testARunWithoutAColorGetsTheDynamicTextColor() {
    let highlighted = NSMutableAttributedString(
      string: "x", attributes: [.foregroundColor: NSColor.systemPink])
    highlighted.append(NSAttributedString(string: " plain"))

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    XCTAssertEqual(
      normalized.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .systemPink,
      "theme token colors are kept")
    XCTAssertEqual(
      normalized.attribute(.foregroundColor, at: 2, effectiveRange: nil) as? NSColor, .textColor)
  }

  func testTheTextIsUnchanged() {
    let highlighted = NSAttributedString(string: "let x = \"é\" // ✓\n")
    XCTAssertEqual(
      HighlightNormalizer.normalized(highlighted, style: light).string, highlighted.string)
  }

  // MARK: - Diff lines

  private func hex(_ value: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
      blue: CGFloat(value & 0xFF) / 255, alpha: 1)
  }

  private func foreground(of text: NSAttributedString, at index: Int = 0) throws -> NSColor {
    try XCTUnwrap(text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor)
  }

  /// WCAG contrast of `color` on the system text background of `appearance`.
  private func contrast(_ color: NSColor, on appearance: NSAppearance.Name) -> CGFloat {
    var background = NSColor.white
    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
      background = NSColor.textBackgroundColor.usingColorSpace(.sRGB)!
    }
    func luminance(_ color: NSColor) -> CGFloat {
      let rgb = color.usingColorSpace(.sRGB)!
      func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
        + 0.0722 * linear(rgb.blueComponent)
    }
    let (a, b) = (luminance(color), luminance(background))
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  /// xcode's `.hljs-addition` / `.hljs-deletion`: a green or red background, black text.
  func testABackgroundOnlyAddedOrRemovedLineGetsAReadableGreenOrRedTextColor() throws {
    let highlighted = NSMutableAttributedString(
      string: "+added\n-removed",
      attributes: [.foregroundColor: hex(0x000000)])
    highlighted.addAttribute(
      .backgroundColor, value: hex(0xBAEEBA), range: NSRange(location: 0, length: 6))
    highlighted.addAttribute(
      .backgroundColor, value: hex(0xFFC8BD), range: NSRange(location: 7, length: 8))

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    let added = try foreground(of: normalized, at: 0).usingColorSpace(.sRGB)!
    let removed = try foreground(of: normalized, at: 7).usingColorSpace(.sRGB)!
    XCTAssertGreaterThan(added.greenComponent, added.redComponent, "added reads green")
    XCTAssertGreaterThan(removed.redComponent, removed.greenComponent, "removed reads red")
    XCTAssertGreaterThanOrEqual(contrast(added, on: .aqua), 4.5)
    XCTAssertGreaterThanOrEqual(contrast(removed, on: .aqua), 4.5)
    XCTAssertEqual(try foreground(of: normalized, at: 6), hex(0x000000), "the newline is untouched")
  }

  /// github-dark colors the text of added and removed lines itself; that color is kept.
  func testADiffLineWhoseThemeColorsTheTextKeepsThatColor() throws {
    let highlighted = NSAttributedString(
      string: "+added",
      attributes: [.foregroundColor: hex(0xAFF5B4), .backgroundColor: hex(0x033A16)])

    let normalized = HighlightNormalizer.normalized(highlighted, style: dark)

    XCTAssertEqual(try foreground(of: normalized), hex(0xAFF5B4))
  }

  /// xcode's `.hljs-formula` block: a gray background carries no diff meaning.
  func testAGrayBackgroundLeavesTheTextColorAlone() throws {
    let highlighted = NSAttributedString(
      string: "x^2", attributes: [.foregroundColor: hex(0x000000), .backgroundColor: hex(0xEEEEEE)])

    let normalized = HighlightNormalizer.normalized(highlighted, style: light)

    XCTAssertEqual(try foreground(of: normalized), hex(0x000000))
  }

  func testDiffTintsReadOnBothSystemTextBackgrounds() {
    for tint in [DiffTint.added, .removed] {
      XCTAssertGreaterThanOrEqual(contrast(tint.color(for: .light), on: .aqua), 4.5, "\(tint) light")
      XCTAssertGreaterThanOrEqual(contrast(tint.color(for: .dark), on: .darkAqua), 4.5, "\(tint) dark")
    }
  }
}
