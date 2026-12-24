import CommandOSShell
import SwiftUI

/// The "Project" menu: the recent projects, the open one checked, the first nine on ⌃⌘1–⌃⌘9 (keys
/// from `ShortcutCatalog`) — the keyboard way to the window title's project menu. Switching
/// goes through `AppModel.select(_:)`; every project keeps its editor tabs. Every item
/// is off while the workspace window has a sheet up: a switch would drop the sheet mid-task (the
/// Worktrees sheet mid-removal would lose its result).
struct ProjectCommands: Commands {
  let model: AppModel

  /// ⌃⌘1–⌃⌘9: one chord per recent, in recents order.
  private static let shortcutCount = 9

  var body: some Commands {
    CommandMenu("Project") {
      let isSheetUp = model.mainWindowSheets.isSheetUp
      let titles = RecentProjects.menuTitles(model.recentProjects)
      ForEach(Array(model.recentProjects.enumerated()), id: \.element.id) { index, project in
        let item = Toggle(
          ProjectMenu.title(titles[project.id] ?? project.name, isMissing: model.isMissing(project)),
          isOn: Binding(
            get: { model.selection == project.id },
            set: { isOn in if isOn { model.select(project.id) } }))
        if index < Self.shortcutCount {
          item.catalogShortcut(.switchProject, index: index).disabled(isSheetUp)
        } else {
          item.disabled(isSheetUp)
        }
      }
      if model.recentProjects.isEmpty {
        Text("No Recent Projects")
      }
      Divider()
      // Open Project… stays in the File menu (⌘O).
      Button(model.selectedProject.map { "Remove “\($0.name)” from Recents" } ?? "Remove from Recents") {
        if let project = model.selectedProject { model.removeRecent(project) }
      }
      .disabled(model.selectedProject == nil || isSheetUp)
    }
  }
}
