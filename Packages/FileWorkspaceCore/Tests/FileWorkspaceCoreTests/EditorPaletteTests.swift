import AppKit
import ThemeCore
import ThemeCoreAppKit
import XCTest

@testable import FileWorkspaceCore

/// Themes plan §8 (TH3 core): a named theme's editor colors reach every place the editor draws text or
/// the gutter; System (no palette) keeps today's dynamic system colors.
@MainActor
final class EditorPaletteTests: XCTestCase {
  private let claudeDark = ThemeResolution.resolve(theme: .claudeDark, systemIsDark: false, editorOverride: .automatic).editor
  private let harborLight = ThemeResolution.resolve(theme: .harborLight, systemIsDark: true, editorOverride: .automatic).editor
  private let systemDark = ThemeResolution.resolve(theme: .system, systemIsDark: true, editorOverride: .automatic).editor

  private func palette(_ look: EditorLook) throws -> EditorPalette { try XCTUnwrap(look.palette) }

  // MARK: Style

  func testALookBecomesAStyle() {
    XCTAssertEqual(EditorStyle(look: claudeDark), EditorStyle(appearance: .dark, palette: claudeDark.palette))
    XCTAssertEqual(EditorStyle(look: harborLight).appearance, .light)
    XCTAssertEqual(EditorStyle(look: systemDark), EditorStyle(appearance: .dark), "System: no palette")
    XCTAssertEqual(EditorStyle(look: claudeDark, fontSize: 16).fontSize, 16)
  }

  func testChangingTheAppearanceKeepsThePalette() {
    let style = EditorStyle(look: claudeDark)
    XCTAssertEqual(style.with(appearance: .light).palette, claudeDark.palette)
  }

  func testTheTextColorIsThePalettesOrTheDynamicSystemColor() throws {
    XCTAssertEqual(EditorStyle(look: harborLight).textColor, try palette(harborLight).text.nsColor)
    XCTAssertEqual(EditorStyle(look: systemDark).textColor, NSColor.textColor)
  }

  // MARK: Text

  func testAColorlessHighlightedRunGetsThePaletteText() throws {
    let normalized = HighlightNormalizer.normalized(
      NSAttributedString(string: "let x = 1"), style: EditorStyle(look: claudeDark))
    let color = normalized.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    XCTAssertEqual(color, try palette(claudeDark).text.nsColor)
  }

  func testPlainTextUsesThePaletteText() throws {
    let plain = PlainTextStyler.attributedString(for: "plain", style: EditorStyle(look: harborLight, fontSize: 15))
    XCTAssertEqual(plain.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, try palette(harborLight).text.nsColor)
    XCTAssertEqual(plain.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, EditorStyle.font(ofSize: 15))
    let system = PlainTextStyler.attributedString(for: "plain", style: EditorStyle(look: systemDark))
    XCTAssertEqual(system.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, NSColor.textColor)
  }

  /// A file the highlighter cannot style still shows in the theme's text color.
  func testTheSchedulersPlainFallbackUsesThePaletteText() async throws {
    let fake = FakeSyntaxHighlighter()
    fake.result = nil
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)
    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: "let x = 1", language: .named("swift"), style: EditorStyle(look: claudeDark)) {
      received = $0
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 5)
    let styled = try XCTUnwrap(received)
    XCTAssertEqual(styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, try palette(claudeDark).text.nsColor)
  }

  // MARK: Switching looks

  func testSetLookReportsAChangeOnlyWhenItDiffers() {
    let controller = EditorHighlightController(
      highlighter: FakeSyntaxHighlighter(), style: EditorStyle(look: systemDark))
    XCTAssertFalse(controller.setLook(systemDark))
    XCTAssertTrue(controller.setLook(claudeDark), "same appearance, new palette")
    XCTAssertEqual(controller.style, EditorStyle(look: claudeDark))
    XCTAssertFalse(controller.setLook(claudeDark))
  }

  /// Both looks are dark (same syntax theme): a result computed for System dark must still not paint
  /// after the switch to Coral Dark, or its runs would keep the system text color.
  func testAResultForTheOldPaletteIsDiscarded() async throws {
    let requested = expectation(description: "two highlights requested")
    requested.expectedFulfillmentCount = 2
    let scheduler = ManualHighlightScheduler { requested.fulfill() }
    let controller = EditorHighlightController(scheduler: scheduler, style: EditorStyle(look: systemDark))
    var shown: [String] = []

    controller.highlight("let x = 1", language: .named("swift")) { shown.append($0.string) }
    XCTAssertTrue(controller.setLook(claudeDark))
    controller.highlight("let x = 1", language: .named("swift")) { shown.append($0.string) }
    await fulfillment(of: [requested], timeout: 5)

    let old = try XCTUnwrap(scheduler.requests.first { $0.style.palette == nil })
    let new = try XCTUnwrap(scheduler.requests.first { $0.style.palette != nil })
    old.deliver(NSAttributedString(string: "system result"))
    new.deliver(NSAttributedString(string: "claude result"))
    XCTAssertEqual(shown, ["claude result"])
  }

  // MARK: Gutter

  /// The gutter drawn into an sRGB bitmap: its background and numbers in the palette's colors.
  func testTheGutterDrawsInThePaletteColors() throws {
    let harness = GutterHarness(text: (1...5).map { "line \($0)" }.joined(separator: "\n"))
    let colors = try palette(harborLight)
    harness.ruler.palette = colors
    harness.settle()
    let bounds = harness.ruler.bounds
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
      bitsPerPixel: 0)?.retagging(with: .sRGB))
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    harness.ruler.drawHashMarksAndLabels(in: bounds)
    NSGraphicsContext.restoreGraphicsState()

    func matches(_ color: ThemeColor) -> Int {
      var count = 0
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          if abs(pixel.redComponent - color.red) <= 2 / 255, abs(pixel.greenComponent - color.green) <= 2 / 255,
            abs(pixel.blueComponent - color.blue) <= 2 / 255
          {
            count += 1
          }
        }
      }
      return count
    }
    XCTAssertGreaterThan(matches(colors.gutterBackground), rep.pixelsWide * rep.pixelsHigh / 2, "gutter background")
    // Numbers are antialiased 10 pt text, so no pixel is exactly the palette color. Harbor Light's muted
    // and text colors are navy (blue well above red); the system's gray numbers are neutral.
    var darkest: NSColor?
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide {
        guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if pixel.brightnessComponent < (darkest?.brightnessComponent ?? 1) { darkest = pixel }
      }
    }
    let ink = try XCTUnwrap(darkest)
    XCTAssertLessThan(ink.brightnessComponent, 0.7, "numbers were drawn")
    XCTAssertGreaterThan(ink.blueComponent - ink.redComponent, 0.08, "numbers in the palette's navy, not system gray")
  }
}
