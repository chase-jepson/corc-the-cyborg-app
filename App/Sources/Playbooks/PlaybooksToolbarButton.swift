import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// The main window's Playbooks toolbar button, beside Usage: opens the Playbooks window (plan §3.11;
/// lane PB4 owns this body). A dot marks unread new or reopened findings, a fence breach or a
/// self-paused playbook (`PlaybookLibrary.hasUnread`). System colors in every theme, as the toolbar is
/// the system's (themes plan A14.1).
///
/// A click with an unread run opens the window at the newest one, across every playbook and project
/// (Chase 2026-10-01); with none, at the newest self-paused playbook. `PlaybookLibrary.toolbarRun` names
/// the run; the click reveals it through the same reveal a notification click uses. With neither it
/// opens the window as it was.
///
/// A notification click does not come through here: `PlaybookNotificationRoute` opens the window from
/// the app, so it opens with this window closed or under a sheet. A second path here would open it
/// again on a project switch or when a sheet goes down. The button sits in the detail column's toolbar
/// and is rebuilt on every project switch, so it keeps no state of its own.
struct PlaybooksToolbarButton: View {
  @Environment(\.openWindow) private var openWindow
  @Environment(AppModel.self) private var model

  var body: some View {
    let library = model.playbooks?.library
    let hasUnread = library?.hasUnread ?? false
    // "New results" only for an unread run; a self-pause alone says so (QA pass 5 B7).
    let text = PlaybookToolbarText(hasUnread: hasUnread, hasUnreadRun: library?.hasUnreadRun ?? false)
    Button {
      if let playbooks = model.playbooks, let run = playbooks.library.toolbarRun { playbooks.reveal(run) }
      openWindow(id: PlaybooksView.windowID)
    } label: {
      Label {
        Text("Playbooks")
      } icon: {
        // One structure whether or not the dot shows: only its opacity changes.
        Image(systemName: "checklist")
          .overlay(alignment: .topTrailing) {
            Circle()
              .fill(SystemRoleStyle(.accent))
              .frame(width: 6, height: 6)
              .offset(x: 3, y: -2)
              .opacity(hasUnread ? 1 : 0)
          }
      }
    }
    .help(text.help)
    .accessibilityLabel(text.accessibilityLabel)
  }
}
