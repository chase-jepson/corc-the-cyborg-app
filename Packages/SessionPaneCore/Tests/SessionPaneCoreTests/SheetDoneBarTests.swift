import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

@testable import SessionPaneCore

/// QA F9 (2026-09-30): the Agents sheet had no Done button, and once its terminal held focus, Esc went
/// to the agent (right for a terminal), so the sheet could not be closed. `SheetDoneBar` gives a visible
/// Done that takes neither Return nor Esc from the terminal. (A click on it could not be driven in an
/// off-screen window; that stays a headed check.)
@MainActor
final class SheetDoneBarTests: XCTestCase {
  final class Counter {
    var taps = 0
  }

  /// Draws its controls as the key window's, where key equivalents are looked up.
  final class KeyWindow: QuietWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
  }

  private func settle(_ view: NSView) {
    for _ in 0..<5 {
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
  }

  /// The bar in a borderless key window that is never shown. The caller closes the window.
  private func hostedBar(counter: Counter) -> NSWindow {
    _ = NSApplication.shared
    let window = KeyWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 80), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SheetDoneBar(help: "Close") { counter.taps += 1 }.frame(width: 400))
    window.contentView = host
    settle(host)
    return window
  }

  private func key(_ characters: String, keyCode: UInt16, in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
  }

  /// The terminal above the bar owns Return and Esc: neither may reach Done as a key equivalent, which
  /// the window checks before the focused terminal gets the key.
  func testDoneTakesNeitherReturnNorEsc() throws {
    let counter = Counter()
    let window = hostedBar(counter: counter)
    defer { window.close() }

    XCTAssertFalse(window.performKeyEquivalent(with: key("\r", keyCode: 36, in: window)), "Return")
    XCTAssertFalse(window.performKeyEquivalent(with: key("\u{1b}", keyCode: 53, in: window)), "Esc")
    settle(try XCTUnwrap(window.contentView))
    XCTAssertEqual(counter.taps, 0)
  }

  /// The raw pixels of `view`, 300 × 60 pt, in a borderless window that is never shown.
  private func pixels(_ view: some View, appearance: NSAppearance.Name) throws -> [UInt8] {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 300, height: 60)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.appearance = NSAppearance(named: appearance)
    let host = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height))
    host.frame = frame
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: frame))
    host.cacheDisplay(in: frame, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
  }

  /// The bar's layout, drawn plain or in the theme's content colors.
  private struct Reference: View {
    let themed: Bool

    var body: some View {
      let bar = VStack(spacing: 0) {
        Divider()
        HStack {
          Spacer()
          Button("Done") {}
        }
        .padding(12)
      }
      if themed { bar.cockpitContentForeground() } else { bar }
    }
  }

  /// Review L3: in a named theme, Done draws in the theme's content colors like the rest of the sheet,
  /// not as macOS's own button. (The plain and themed references differ, so the check can fail.)
  func testDoneDrawsInTheThemesContentColors() throws {
    for theme in [ThemeID.claudeDark, .harborLight] {
      let resolution = ThemeResolution.resolve(theme: theme, systemIsDark: false, editorOverride: .automatic)
      let appearance: NSAppearance.Name = theme.palette?.appearance == .dark ? .darkAqua : .aqua
      let bar = try pixels(SheetDoneBar(help: "Close") {}.themedRoot(resolution), appearance: appearance)
      let themed = try pixels(Reference(themed: true).themedRoot(resolution), appearance: appearance)
      let plain = try pixels(Reference(themed: false).themedRoot(resolution), appearance: appearance)
      XCTAssertNotEqual(plain, themed, "\(theme): the theme changes the button")
      XCTAssertEqual(bar, themed, "\(theme)")
    }
  }
}
