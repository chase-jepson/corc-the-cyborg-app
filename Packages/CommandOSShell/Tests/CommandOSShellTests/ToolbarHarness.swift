import AppKit
import SwiftUI
import XCTest

/// A titled window that is never shown, whose toolbar and title SwiftUI fills (scene bridging), for
/// toolbar tests: what items the toolbar builds, their names and menus, and where they sit.
@MainActor
final class ToolbarHarness {
  let window: NSWindow

  init<Content: View>(width: CGFloat = 1280, _ content: Content) {
    _ = NSApplication.shared
    let frame = NSRect(x: -10_000, y: -10_000, width: width, height: 600)
    window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.toolbarStyle = .unified
    let hosting = NSHostingController(rootView: content)
    hosting.sceneBridgingOptions = [.toolbars, .title]
    window.contentViewController = hosting
    window.setFrame(frame, display: false)
    settle()
  }

  func close() {
    window.close()
  }

  /// Lets SwiftUI build the toolbar and AppKit lay it out: a fixed number of short run-loop turns.
  func settle() {
    for _ in 0..<25 {
      window.layoutIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
    window.layoutIfNeeded()
  }

  var items: [NSToolbarItem] {
    window.toolbar?.items ?? []
  }

  func item(labeled label: String) -> NSToolbarItem? {
    items.first { $0.label == label }
  }

  /// The overflow form's submenu: a menu item's own items, empty for a button.
  func submenuTitles(of item: NSToolbarItem) -> [String] {
    item.menuFormRepresentation?.submenu?.items.map(\.title) ?? []
  }

  /// Every view in the window's frame (title bar included) whose class name starts with `name`.
  func views(named name: String) -> [NSView] {
    guard let root = window.contentView?.superview else { return [] }
    return Self.descendants(of: root).filter { "\(type(of: $0))".hasPrefix(name) }
  }

  /// The view that draws `item` in the toolbar (an `NSToolbarItemViewer`).
  func viewer(of item: NSToolbarItem) -> NSView? {
    var ancestor = item.view?.superview
    while let current = ancestor, "\(type(of: current))" != "NSToolbarItemViewer" {
      ancestor = current.superview
    }
    return ancestor
  }

  /// Where `item` is drawn, in the toolbar's coordinates.
  func frameInToolbar(of item: NSToolbarItem) -> NSRect? {
    guard let viewer = viewer(of: item), let toolbarView = views(named: "NSToolbarView").first else { return nil }
    return viewer.convert(viewer.bounds, to: toolbarView)
  }

  private static func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants(of:))
  }
}
