import AppKit
import SwiftUI
import ThemeCore
import XCTest

/// Renders SwiftUI off screen for pixel tests: a borderless window far from any display, never ordered
/// in, at 1x. Pixels come back in sRGB, rows top to bottom (like the contrast table, which measures sRGB).
/// The window draws in sRGB, not in the main display's profile: that profile changes with the monitor
/// (a regenerated MAG 346CQ profile moved a drawn fill 1.38 levels off its role, 2026-10-31). The
/// conversion below then only reads the bitmap's own space.
@MainActor
enum OffscreenRender {
  /// A window whose controls draw as the key window's (the tint reaches them on screen).
  final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
  }

  static func srgbPixels(
    _ view: some View, size: CGSize, appearance: NSAppearance.Name, key: Bool = false
  ) throws -> [[ThemeColor]] {
    _ = NSApplication.shared
    let frame = NSRect(origin: .zero, size: size)
    let origin = frame.offsetBy(dx: -10_000, dy: -10_000)
    let window: NSWindow = key
      ? KeyWindow(contentRect: origin, styleMask: [.borderless], backing: .buffered, defer: false)
      : NSWindow(contentRect: origin, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.colorSpace = .sRGB
    window.appearance = NSAppearance(named: appearance)
    let root = view
      .environment(\.controlActiveState, key ? .key : .inactive)
      .frame(width: size.width, height: size.height)
    let host = NSHostingView(rootView: root)
    host.frame = frame
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: frame))
    host.cacheDisplay(in: frame, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return (0..<rep.pixelsHigh).map { y in
      (0..<rep.pixelsWide).map { x in
        let i = y * rep.bytesPerRow + x * rep.samplesPerPixel
        var components = (0..<4).map { CGFloat(data[i + $0]) / 255 }
        let pixel = NSColor(colorSpace: rep.colorSpace, components: &components, count: 4).usingColorSpace(.sRGB)!
        return ThemeColor(red: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent)
      }
    }
  }

  /// The colors of `pixels`, most common first.
  static func ranked(_ pixels: [[ThemeColor]]) -> [ThemeColor] {
    var counts: [String: (ThemeColor, Int)] = [:]
    for color in pixels.joined() { counts[color.hex, default: (color, 0)].1 += 1 }
    return counts.values.sorted { $0.1 > $1.1 }.map(\.0)
  }
}
