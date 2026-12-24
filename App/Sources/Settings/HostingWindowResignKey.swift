import AppKit
import SwiftUI

extension View {
  /// Runs `action` when the window hosting this view stops being key — never for another window. A
  /// Settings tab commits its text drafts this way when you click away. A macOS TabView keeps hidden
  /// tabs subscribed, so an unfiltered notification committed their drafts whenever ANY window
  /// resigned key (F1).
  func onHostingWindowResignKey(perform action: @escaping () -> Void) -> some View {
    modifier(HostingWindowKeyChange(name: NSWindow.didResignKeyNotification, action: action))
  }

  /// Runs `action` when the window hosting this view becomes key — never for another window. Settings
  /// checks sign-in again when it comes back to the front on the Agents tab (PP5).
  func onHostingWindowBecomeKey(perform action: @escaping () -> Void) -> some View {
    modifier(HostingWindowKeyChange(name: NSWindow.didBecomeKeyNotification, action: action))
  }
}

private struct HostingWindowKeyChange: ViewModifier {
  let name: Notification.Name
  let action: () -> Void
  @State private var host = WeakWindow()

  func body(content: Content) -> some View {
    content
      .background(WindowReader { host.window = $0 })
      .onReceive(NotificationCenter.default.publisher(for: name)) { note in
        guard let window = host.window, (note.object as? NSWindow) === window else { return }
        action()
      }
  }
}

/// Holds the hosting window weakly, so a view never keeps its own window alive.
private final class WeakWindow {
  weak var window: NSWindow?
}

/// Reports the window its view is in, each time that changes.
private struct WindowReader: NSViewRepresentable {
  let onChange: (NSWindow?) -> Void

  func makeNSView(context: Context) -> WindowTrackingView {
    let view = WindowTrackingView()
    view.onChange = onChange
    return view
  }

  func updateNSView(_ view: WindowTrackingView, context: Context) {
    view.onChange = onChange
  }
}

private final class WindowTrackingView: NSView {
  var onChange: ((NSWindow?) -> Void)?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onChange?(window)
  }
}
