import AppKit
import XCTest

@testable import SessionPaneCore

@MainActor
final class VisibleHitTestingTests: XCTestCase {
  /// A 100-point-tall scroll view over a 400-point grid: the top cell is on screen, the bottom one is
  /// scrolled away. The window is never shown.
  private func makeGrid() -> (window: NSWindow, shown: NSView, scrolledAway: NSView) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: .borderless,
      backing: .buffered, defer: true)
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 100, width: 200, height: 100))
    let grid = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
    let shown = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    let scrolledAway = NSView(frame: NSRect(x: 0, y: 300, width: 200, height: 100))
    grid.addSubview(shown)
    grid.addSubview(scrolledAway)
    scroll.documentView = grid
    window.contentView?.addSubview(scroll)
    scroll.contentView.scroll(to: .zero)
    return (window, shown, scrolledAway)
  }

  private func center(of view: NSView) -> NSPoint {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
  }

  func testACellScrolledOutOfTheGridIsNotHit() {
    let (window, _, scrolledAway) = makeGrid()
    // The bug's geometry: the hidden cell's bounds still cover this window point.
    let point = center(of: scrolledAway)
    XCTAssertTrue(scrolledAway.bounds.contains(scrolledAway.convert(point, from: nil)))
    XCTAssertFalse(scrolledAway.visiblyContains(windowPoint: point))
    _ = window
  }

  func testACellOnScreenIsHit() {
    let (window, shown, _) = makeGrid()
    XCTAssertTrue(shown.visiblyContains(windowPoint: center(of: shown)))
    _ = window
  }
}
