import SwiftUI

/// Hands the menu bar's `openWindow` to `PlaybookNotificationRoute`, so a notification click opens the
/// Playbooks window even with no window open: a window's `openWindow` goes away with the window, the
/// menu bar's lasts as long as the app. SwiftUI builds this before launch ends and again whenever the
/// commands rebuild; the route still opens each click once (`WindowRevealGate`).
///
/// The empty group is load-bearing. SwiftUI never builds a body that is `EmptyCommands()`, or a view
/// alone, so no click could open the window (lane-reveal probe, 2026-09-30). It adds no menu item.
struct PlaybookRevealCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    let _ = PlaybookNotificationRoute.useWindowOpener(openWindow)
    CommandGroup(after: .windowList) { EmptyView() }
  }
}
