import SwiftUI

/// Hands the menu bar's `openWindow` to the panel, so `showWorkspaceWindow()` can reopen a closed workspace window
/// (a closed SwiftUI window comes back only through an `openWindow`; a window's own goes away with it, the menu
/// bar's lasts as long as the app). The `PlaybookRevealCommands` pattern: SwiftUI builds this before launch ends and
/// again whenever the commands rebuild, and the panel keeps the latest.
///
/// The empty group is load-bearing: SwiftUI never builds a body that is `EmptyCommands()`. It adds no menu item.
struct CorcPanelCommands: Commands {
  let model: AppModel
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    let _ = model.corc?.panel.useWindowOpener(openWindow)
    CommandGroup(after: .windowList) { EmptyView() }
  }
}
