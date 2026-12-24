import AppKit
import WebKit

/// The avatar's web view: a picture of Corc that takes no input. The panel's interaction layer over it takes the
/// clicks, the hover and the drags (`CorcInteractionView`), so the page needs no input code. Q1 saw WebKit's own
/// context menu ("Reload") on a right-click on Corc: here no press reaches WebKit, and a menu WebKit still opens is
/// emptied before it shows.
@MainActor
final class CorcAvatarWebView: WKWebView {
  /// Never under a press: AppKit gives the press to the layer over Corc or to the panel, never to the page.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func menu(for event: NSEvent) -> NSMenu? { nil }

  override func rightMouseDown(with event: NSEvent) {}

  /// AppKit calls this before it shows a context menu for the view: an empty menu shows nothing.
  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    menu.removeAllItems()
  }
}
