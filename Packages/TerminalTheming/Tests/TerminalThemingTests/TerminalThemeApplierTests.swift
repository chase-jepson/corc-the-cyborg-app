import AppKit
import SwiftTerm
import TerminalCore
import ThemeCore
import XCTest

@testable import TerminalTheming

/// The applier against a real SwiftTerm 1.18.0 `TerminalView` in an off-screen window (pixels read at
/// 1x with `cacheDisplay`, memory note headless-appkit-geometry-tests), plus the view's own answers to
/// color queries (themes plan §7, A1, A13).
@MainActor
final class TerminalThemeApplierTests: XCTestCase {
  private final class Capture: NSObject, TerminalViewDelegate {
    var sent = Data()
    var sizeChanges = 0
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { sizeChanges += 1 }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private let palettes: [(String, TerminalPalette?)] = [
    ("System dark (untouched)", nil), ("System Light", .systemLight), ("Coral Dark", .claudeDark),
    ("Aurora Dark", .auroraDark), ("Harbor Light", .harborLight),
  ]
  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    for window in windows { window.close() }
    windows = []
    try await super.tearDown()
  }

  /// A pane-sized view in its own off-screen window, with a capturing delegate.
  private func makeView() -> (TerminalView, Capture) {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 480, height: 240)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    let view = TerminalView(frame: frame)
    let capture = Capture()
    view.terminalDelegate = capture
    window.contentView?.addSubview(view)
    view.layoutSubtreeIfNeeded()
    return (view, capture)
  }

  private func answers(of view: TerminalView, _ capture: Capture, to query: String) -> String {
    capture.sent = Data()
    view.feed(text: query)
    return String(decoding: capture.sent, as: UTF8.self)
  }

  /// The pixels of a rendering, 8-bit sRGB RGBA (premultiplied), 1x.
  private struct Pixels: Equatable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    /// Opaque pixels within 3/255 per channel of `color`.
    func count(_ color: ThemeColor) -> Int {
      func near(_ byte: UInt8, _ unit: Double) -> Bool { abs(Double(byte) - unit * 255) <= 3 }
      return stride(from: 0, to: bytes.count, by: 4).filter {
        bytes[$0 + 3] == 255 && near(bytes[$0], color.red) && near(bytes[$0 + 1], color.green)
          && near(bytes[$0 + 2], color.blue)
      }.count
    }

    /// The lowest Rec. 601 luma among opaque pixels.
    var darkestLuma: Double {
      stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0 + 3] == 255 }.map {
        (0.299 * Double(bytes[$0]) + 0.587 * Double(bytes[$0 + 1]) + 0.114 * Double(bytes[$0 + 2])) / 255
      }.min() ?? 1
    }
  }

  private static func context(width: Int, height: Int) -> CGContext {
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  }

  private static func pixels(of context: CGContext) -> Pixels {
    let count = context.width * context.height * 4
    let bytes = Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: count))
    return Pixels(width: context.width, height: context.height, bytes: bytes)
  }

  /// The view's cells as SwiftTerm draws them, in exact sRGB (a `cacheDisplay` bitmap is color-matched,
  /// so it cannot pin a hex). SwiftTerm queues its redraw on the main queue: let it run first. The
  /// default background is the view layer's color, which a layer render leaves out — checked by value.
  private func render(_ view: TerminalView) -> Pixels {
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let context = Self.context(width: Int(view.bounds.width), height: Int(view.bounds.height))
    view.layer!.displayIfNeeded()
    view.layer!.render(in: context)
    return Self.pixels(of: context)
  }

  /// The block caret as its own layer draws it (a view render leaves the caret layer out).
  private func renderCaret(of view: TerminalView) throws -> Pixels {
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let caret = try XCTUnwrap(view.subviews.first { String(describing: type(of: $0)) == "CaretView" })
    let layer = try XCTUnwrap(caret.layer)
    let context = Self.context(width: Int(caret.bounds.width), height: Int(caret.bounds.height))
    layer.delegate?.draw?(layer, in: context)
    return Self.pixels(of: context)
  }

  private func layerBackground(_ view: TerminalView) throws -> ThemeColor {
    let color = try XCTUnwrap(view.layer?.backgroundColor?.converted(
      to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components)
    return ThemeColor(red: color[0], green: color[1], blue: color[2])
  }

  // MARK: Query answers

  /// What the read-loop responder answers (before a view exists) equals what the themed view answers.
  func testTheViewAnswersTheReportedColorsForEveryPalette() {
    let queries = "\u{1B}]10;?\u{1B}\\\u{1B}]11;?\u{1B}\\"
    let defaults = TerminalViewDefaults.capture()
    for (name, palette) in palettes {
      let (view, capture) = makeView()
      TerminalThemeApplier.apply(palette, to: view, defaults: defaults)
      var responder = TerminalColorQueryResponder(colors: TerminalThemeApplier.reportedColors(for: palette))
      let expected = String(decoding: responder.replies(to: Data(queries.utf8)), as: UTF8.self)
      XCTAssertFalse(expected.isEmpty)
      XCTAssertEqual(answers(of: view, capture, to: queries), expected, name)
    }
  }

  /// Help (Terminal Tips) says: on a light terminal the 16 ANSI whites are dark grey, but the 256-color
  /// palette's whites and light greys stay light, close to the background. SwiftTerm derives the 256
  /// colors from the 16 (`.base16Lab`, its ramp always dark → light), so this pins that claim.
  func testOnALightTerminalThe256ColorWhitesStayCloseToTheBackground() throws {
    let defaults = TerminalViewDefaults.capture()
    for palette in [TerminalPalette.systemLight, .harborLight] {
      let (view, capture) = makeView()
      TerminalThemeApplier.apply(palette, to: view, defaults: defaults)
      for index in [231, 255] {
        let reply = answers(of: view, capture, to: "\u{1B}]4;\(index);?\u{1B}\\")
        let channels = try XCTUnwrap(reply.firstMatch(of: /rgb:([0-9a-f]+)\/([0-9a-f]+)\/([0-9a-f]+)/), "no answer for \(index)")
        let color = ThemeColor(
          red: Double(Int(channels.1, radix: 16)!) / 65535, green: Double(Int(channels.2, radix: 16)!) / 65535,
          blue: Double(Int(channels.3, radix: 16)!) / 65535)
        XCTAssertLessThan(ThemeColor.contrast(color, palette.background), 1.5, "256-color \(index) is faint")
      }
      XCTAssertGreaterThan(ThemeColor.contrast(palette.ansi[7], palette.background), 3, "ANSI white is readable")
    }
  }

  func testSystemDarkReportsSwiftTermsDefaults() {
    XCTAssertEqual(TerminalThemeApplier.reportedColors(for: nil), .swiftTermDefaults)
  }

  // MARK: Restoring System

  /// Named, then System: the view equals one that was never themed — colors, ANSI answers, caret (the
  /// dynamic system color itself), selection, and rendered pixels.
  func testRestoringSystemEqualsAFreshView() throws {
    let defaults = TerminalViewDefaults.capture()
    let (fresh, freshCapture) = makeView()
    let (themed, themedCapture) = makeView()
    TerminalThemeApplier.apply(.harborLight, to: themed, defaults: defaults)
    TerminalThemeApplier.apply(nil, to: themed, defaults: defaults)

    XCTAssertEqual(themed.nativeForegroundColor, fresh.nativeForegroundColor)
    XCTAssertEqual(themed.nativeBackgroundColor, fresh.nativeBackgroundColor)
    XCTAssertEqual(themed.caretColor, NSColor.selectedControlColor, "the dynamic caret color, not an RGB copy")
    XCTAssertEqual(themed.caretColor, fresh.caretColor)
    XCTAssertNil(themed.caretTextColor)
    XCTAssertEqual(themed.selectedTextBackgroundColor, fresh.selectedTextBackgroundColor)
    XCTAssertEqual(themed.selectedTextForegroundColor, fresh.selectedTextForegroundColor)
    // 0–15, plus two derived 256-color entries (a cube red and a gray), which some palette strategies
    // compute from the background and foreground.
    let queries = ((0...15).map { $0 } + [196, 244]).map { "\u{1B}]4;\($0);?\u{1B}\\" }.joined()
      + "\u{1B}]10;?\u{1B}\\\u{1B}]11;?\u{1B}\\"
    XCTAssertEqual(answers(of: themed, themedCapture, to: queries), answers(of: fresh, freshCapture, to: queries))

    let sample = "plain \u{1B}[31mred\u{1B}[0m \u{1B}[1;34mblue\u{1B}[0m █\r\n"
    fresh.feed(text: sample)
    themed.feed(text: sample)
    XCTAssertEqual(render(themed), render(fresh))
    XCTAssertEqual(try layerBackground(themed).hex, try layerBackground(fresh).hex)
  }

  // MARK: Live re-coloring

  /// Text already on screen and in scrollback takes the new colors; the terminal never resizes.
  func testApplyRecolorsExistingTextAndScrollbackWithoutAResize() throws {
    let defaults = TerminalViewDefaults.capture()
    let (view, capture) = makeView()
    let columns = view.terminal.cols
    let rows = view.terminal.rows
    view.feed(text: "\u{1B}[31m████\u{1B}[0m first line, red\r\n")
    XCTAssertGreaterThan(render(view).count(TerminalPalette.swiftTermDefaults.ansi[1]), 40, "precondition: red")
    view.feed(text: String(repeating: "filler\r\n", count: rows + 5))
    view.feed(text: "████ default foreground\r\n")
    XCTAssertGreaterThan(render(view).count(TerminalPalette.swiftTermDefaults.foreground), 40, "precondition: grey")

    let palette = TerminalPalette.harborLight
    TerminalThemeApplier.apply(palette, to: view, defaults: defaults)
    let after = render(view)
    XCTAssertEqual(try layerBackground(view).hex, palette.background.hex, "background")
    XCTAssertGreaterThan(after.count(palette.foreground), 40, "a default-foreground block in the new text color")
    XCTAssertEqual(after.count(TerminalPalette.swiftTermDefaults.foreground), 0, "no old text color left")

    view.scroll(toPosition: 0)
    let top = render(view)
    XCTAssertGreaterThan(top.count(palette.ansi[1]), 40, "the red block in scrollback, in the new red")
    XCTAssertEqual(top.count(TerminalPalette.swiftTermDefaults.ansi[1]), 0, "no old red left")
    XCTAssertEqual(capture.sizeChanges, 0, "a theme change never resizes the terminal")
    XCTAssertEqual(view.terminal.cols, columns)
    XCTAssertEqual(view.terminal.rows, rows)
  }

  /// A6: the glyph under a block caret is drawn in accent-contrast on the accent.
  func testTheBlockCaretDrawsItsGlyphInCaretText() throws {
    let defaults = TerminalViewDefaults.capture()
    let (view, _) = makeView()
    view.caretViewTracksFocus = false
    view.feed(text: "\u{1B}[2 qW\u{1B}[D")
    let palette = TerminalPalette.claudeDark
    TerminalThemeApplier.apply(palette, to: view, defaults: defaults)
    XCTAssertEqual(view.caretTextColor, TerminalThemeApplier.nsColor(palette.caretText!))
    let caret = try renderCaret(of: view)
    XCTAssertGreaterThan(caret.count(palette.caret!), 40, "the accent caret block")
    // The W is antialiased at 8 × 16 pt, so no pixel is exactly accent-contrast; its core must be dark
    // (accent-contrast), never the light default text (e8e6e3) a missing caret-text color would draw.
    XCTAssertLessThan(caret.darkestLuma, 0.3, "the W under the caret is drawn in accent-contrast")
  }
}
