import AppKit
import CommandOSShell
import SwiftUI

/// The Playbooks window's ways out (plan §3.11): Edit Playbook and Show in Git Panel reach the main
/// window only when the playbook's project is the open one and no sheet is up there (a project
/// switch or a new tab under a sheet would disturb it); Edit falls back to Finder. Show in Finder
/// always works.
@MainActor
struct PlaybookRoutes {
  let model: AppModel
  let openWindow: OpenWindowAction

  /// The main window shows `projectID` and has no sheet up.
  func reachesMainWindow(_ projectID: String) -> Bool {
    model.selectedProject?.id == projectID && !model.mainWindowSheets.isSheetUp
  }

  /// Opens `PLAYBOOK.md` in the main window's editor, or shows it in Finder.
  func edit(_ file: URL, in project: ProjectContext) {
    guard reachesMainWindow(project.id),
      let workspace = FileWorkspaceViewModel.liveWorkspaces.first(where: { $0.project.id == project.id })
    else {
      showInFinder(file)
      return
    }
    workspace.open(file)
    openWindow(id: CommandOSApp.workspaceWindowID)
  }

  func editHelp(for project: ProjectContext) -> String {
    reachesMainWindow(project.id)
      ? "Open PLAYBOOK.md in the main window's editor"
      : "Show PLAYBOOK.md in Finder (the editor opens it when \(project.name) is the open project and no sheet is up)"
  }

  /// A kept copy in the main window's Git panel.
  func showInGitPanel(_ copy: PlaybookCopy) {
    guard reachesMainWindow(copy.projectID) else { return }
    model.gitPanelFocus.show(copy.launchDirectory, for: copy.projectID)
    model.gitPanelFocus.requestReveal()
    openWindow(id: CommandOSApp.workspaceWindowID)
  }

  func gitPanelHelp(for copy: PlaybookCopy) -> String {
    reachesMainWindow(copy.projectID)
      ? "Show this copy's changes in the main window's Git panel"
      : "Open this project in the main window, with no sheet up, to see the copy in its Git panel"
  }

  func showInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}
