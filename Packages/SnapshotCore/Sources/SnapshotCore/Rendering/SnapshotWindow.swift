import AppKit
import SwiftUI

/// A real titled window that never goes on screen. It sits far off every display and ignores every
/// request to order it in, so nothing — not even a view that asks for its window to come forward — can
/// show it. SwiftUI still lays it out and draws it, toolbar and title included, and
/// `SnapshotCapture` renders it to a bitmap.
///
/// It reports the `scale` it was made with as its backing scale factor (a window on no screen has no
/// display to take one from), and it reports itself as the key, main window of an active app, so
/// controls draw as they do in the window Chase is working in rather than a background one.
@MainActor
public final class SnapshotWindow: NSWindow {
  /// Far outside any display arrangement.
  public static let offscreenOrigin = NSPoint(x: -10_000, y: -10_000)

  private let scale: CGFloat

  /// `contentSize` in points; `scale` 1 or 2.
  public init(contentSize: NSSize, scale: CGFloat, appearance: NSAppearance?) {
    self.scale = scale
    super.init(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: contentSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    self.appearance = appearance
    isReleasedWhenClosed = false
    // Never saved for window restoration: this window must leave no trace in saved app state.
    isRestorable = false
    tabbingMode = .disallowed
    animationBehavior = .none
  }

  /// Hosts `rootView` the way a SwiftUI scene would: its navigation title and toolbar go into this
  /// window's title bar. `contentSize` nil sizes the window to the view's own fixed size.
  public static func hosting<Content: View>(
    _ rootView: Content, contentSize: NSSize?, scale: CGFloat, appearance: NSAppearance?,
    toolbarStyle: NSWindow.ToolbarStyle = .automatic
  ) -> SnapshotWindow {
    let controller = NSHostingController(rootView: rootView)
    controller.sceneBridgingOptions = [.title, .toolbars]
    controller.sizingOptions = contentSize == nil ? [.preferredContentSize] : []
    return showing(controller, contentSize: contentSize, scale: scale, appearance: appearance, toolbarStyle: toolbarStyle)
  }

  /// Shows `controller` as the window's content. `contentSize` nil lets the controller size the window
  /// (its preferred content size). `toolbarStyle`: `.preference` for a Settings window.
  public static func showing(
    _ controller: NSViewController, contentSize: NSSize?, scale: CGFloat, appearance: NSAppearance?,
    toolbarStyle: NSWindow.ToolbarStyle = .automatic
  ) -> SnapshotWindow {
    let window = SnapshotWindow(
      contentSize: contentSize ?? NSSize(width: 800, height: 600), scale: scale, appearance: appearance)
    window.toolbarStyle = toolbarStyle
    window.contentViewController = controller
    if let contentSize {
      window.setContentSize(contentSize)
    }
    window.setFrameOrigin(offscreenOrigin)
    return window
  }

  public override var backingScaleFactor: CGFloat { scale }
  public override var isKeyWindow: Bool { true }
  public override var isMainWindow: Bool { true }
  public override var canBecomeKey: Bool { false }
  public override var canBecomeMain: Bool { false }

  // Never on screen: every way in is a no-op.
  public override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
  public override func orderFront(_ sender: Any?) {}
  public override func orderFrontRegardless() {}
  public override func orderBack(_ sender: Any?) {}
  public override func makeKeyAndOrderFront(_ sender: Any?) {}
  public override func makeKey() {}
  public override func makeMain() {}

  // AppKit asks these (private) questions when it picks active or inactive drawing for the title bar
  // and controls. They cost nothing if a release stops asking: the window then draws as inactive.
  @objc private func _hasActiveAppearance() -> Bool { true }
  @objc private func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
  @objc private func _hasKeyAppearance() -> Bool { true }
  @objc private func _hasMainAppearance() -> Bool { true }
  @objc private func _hasActiveControls() -> Bool { true }
}
