import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Draws editor text the way `CodeEditorView` shows it — an `NSTextView` on the system text background —
/// in an off-screen window of a given appearance, and measures the RENDERED pixels. The headed bug was
/// ~#363636 glyphs on a ~#2a2a2a background in dark mode; an attribute check alone cannot prove the
/// color resolves light when drawn, so this one looks at the ink.
@MainActor
final class EditorTextAppearancePixelTests: XCTestCase {
  private let sample = String(repeating: "MWMWMWMW ", count: 4)

  /// Background luminance and the luminance of the ink furthest from it, over the text's first line.
  private func render(
    _ text: NSAttributedString, in appearanceName: NSAppearance.Name
  ) throws -> (background: CGFloat, ink: CGFloat) {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 400, height: 60)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearanceName)
    defer { window.close() }

    let textView = NSTextView(frame: frame)
    textView.isRichText = false
    textView.drawsBackground = true
    textView.backgroundColor = .textBackgroundColor
    textView.textContainerInset = NSSize(width: 6, height: 8)
    textView.textStorage?.setAttributedString(text)
    window.contentView?.addSubview(textView)
    textView.layoutManager?.ensureLayout(for: textView.textContainer!)

    let rect = NSRect(x: 0, y: 0, width: frame.width, height: 30)
    let rep = try XCTUnwrap(textView.bitmapImageRepForCachingDisplay(in: rect))
    textView.cacheDisplay(in: rect, to: rep)

    func luminance(_ x: Int, _ y: Int) -> CGFloat {
      guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
      return 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent
    }
    let background = luminance(1, 1)
    var ink = background
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide {
        let value = luminance(x, y)
        if abs(value - background) > abs(ink - background) { ink = value }
      }
    }
    return (background, ink)
  }

  func testPlainTextDrawsLightGlyphsOnTheDarkBackground() throws {
    let (background, ink) = try render(
      PlainTextStyler.attributedString(for: sample), in: .darkAqua)

    XCTAssertLessThan(background, 0.3, "precondition: the dark text background")
    XCTAssertGreaterThan(ink, background + 0.5, "glyphs must be far lighter than the background")
  }

  func testPlainTextDrawsDarkGlyphsOnTheLightBackground() throws {
    let (background, ink) = try render(
      PlainTextStyler.attributedString(for: sample), in: .aqua)

    XCTAssertGreaterThan(background, 0.7, "precondition: the light text background")
    XCTAssertLessThan(ink, background - 0.5, "glyphs must be far darker than the background")
  }

  func testAnUncoloredHighlightRunDrawsLightGlyphsOnTheDarkBackground() throws {
    let courier = try XCTUnwrap(NSFont(name: "Courier", size: 14))
    let highlighted = NSAttributedString(string: sample, attributes: [.font: courier])
    let (background, ink) = try render(
      HighlightNormalizer.normalized(highlighted, style: EditorStyle(appearance: .dark)), in: .darkAqua)

    XCTAssertGreaterThan(ink, background + 0.5, "glyphs must be far lighter than the background")
  }
}
