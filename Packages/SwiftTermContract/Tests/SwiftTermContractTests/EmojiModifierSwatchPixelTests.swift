import AppKit
import SwiftTerm
import XCTest

/// Vendor/SwiftTerm patch 0001 as the owner sees it: a real `TerminalView` in an off-screen window, its cells
/// rendered at 1x (the layer render `TerminalThemeApplierTests` uses), and its colored pixels counted. Claude
/// 2.1.303's own draws of a skin-tone draft: the box's mark and no-break space, then the tone after Claude's caret
/// move, then the erase (Claude redraws from column 2 only). On SwiftTerm 1.18.0 the tone went into the no-break
/// space in column 1, so the swatch stayed on screen after the erase. `EmojiModifierCellsTests` has the cells.
@MainActor
final class EmojiModifierSwatchPixelTests: XCTestCase {
  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    for window in windows { window.close() }
    windows = []
    try await super.tearDown()
  }

  private func makeView() -> TerminalView {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 320, height: 80)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    let view = TerminalView(frame: frame)
    window.contentView?.addSubview(view)
    view.layoutSubtreeIfNeeded()
    return view
  }

  /// Opaque pixels of the view's cells whose channels spread by 48/255 or more: a color emoji's, never the default
  /// grey text, the inverse caret cell or the background (which a layer render leaves out). SwiftTerm queues its
  /// redraw on the main queue: let it run first.
  private func coloredPixels(_ view: TerminalView) -> Int {
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let width = Int(view.bounds.width)
    let height = Int(view.bounds.height)
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    view.layer!.displayIfNeeded()
    view.layer!.render(in: context)
    let bytes = UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4)
    return stride(from: 0, to: bytes.count, by: 4).filter { offset in
      let channels = [bytes[offset], bytes[offset + 1], bytes[offset + 2]]
      return bytes[offset + 3] == 255 && Int(channels.max()!) - Int(channels.min()!) >= 48
    }.count
  }

  /// ⟲ The swatch shows while the tone is in the box, and nothing colored is left once Claude erases it.
  func testAnErasedToneLeavesNoSwatchOnScreen() {
    let view = makeView()
    let esc = "\u{1B}"
    let caretMove = esc + "[H\r" + esc + "[2C"
    let caret = esc + "[7m " + esc + "[27m"
    view.feed(text: "\u{276F}\u{A0}")
    XCTAssertEqual(coloredPixels(view), 0, "Claude's empty box draws no color")
    view.feed(text: caretMove + "\u{1F3FD}" + caret)
    XCTAssertGreaterThan(coloredPixels(view), 50, "the tone's swatch is drawn while it is in the box")
    view.feed(text: caretMove + caret + esc + "[K")
    XCTAssertEqual(coloredPixels(view), 0, "no swatch is left once the tone is erased")
  }
}
