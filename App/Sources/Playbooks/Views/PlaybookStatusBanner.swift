import PlaybookCore
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI

/// Lines above the detail pane about every playbook at once (plan §3.10, §3.11): an unreadable
/// `state.json` with Move Aside and Start Fresh (A15), another Corc running the schedules (A7),
/// and Pause All. Nothing when all is well.
struct PlaybookStatusBanner: View {
  let library: PlaybookLibrary
  let onMoveAside: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      if let reason = library.unreadableState {
        line("exclamationmark.triangle.fill", fill: .missingFolderTint, PlaybookStatusText.unreadableState(reason)) {
          Button("Move Aside and Start Fresh", action: onMoveAside)
            .help("Rename state.json and start with every playbook Off. Nothing is deleted.")
        }
      }
      if library.isSchedulerElsewhere {
        line("macwindow.on.rectangle", fill: .subtleFill, text: .secondaryText,
             "Schedules are run by another copy of Corc.") {
          EmptyView()
        }
      }
      if library.isPauseAll {
        line("pause.circle", fill: .saveConflictTint, "All schedules are paused. Run Now still works.") {
          EmptyView()
        }
      }
    }
  }

  /// Each fill and text color is a pair ThemeContrast measures: text on the missing-folder tint and on
  /// the save-conflict tint, secondary text on the subtle fill.
  private func line(
    _ symbol: String, fill: ThemeRole, text textRole: ThemeRole = .text, _ text: String,
    @ViewBuilder action: () -> some View
  ) -> some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: symbol)
          .foregroundStyle(ThemeRoleStyle(textRole))
          .accessibilityHidden(true)
        // Wraps to the width it gets. No fixed vertical size: the banner sits outside the scroll view,
        // and a height fixed for a narrow first layout pass would grow the window's minimum height.
        Text(text)
          .foregroundStyle(ThemeRoleStyle(textRole))
        Spacer(minLength: 8)
        action()
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      // Never under the toolbar: that is the system's glass (themes plan A14.1).
      .background(ThemeRoleStyle(fill), ignoresSafeAreaEdges: [])
      Divider()
    }
  }
}
