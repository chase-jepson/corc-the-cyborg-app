import CommandOSShell
import SwiftUI
import ThemeCoreSwiftUI

/// The window title's menu (`WindowTitleMenu`): click the project name in the toolbar for the recent
/// projects — the open one checked, a missing folder marked — then Open Project… and Remove from
/// Recents. Switching goes through `AppModel.select(_:)`; every project keeps its tabs. A project with
/// an agent waiting on you shows an orange dot; one whose tabs hold unsaved edits, a gray dot
/// (`ProjectMenuMark`, drawn by `ProjectMenuRow`). The Project menu has the same list, with ⌃⌘1–⌃⌘9
/// (`ProjectCommands`).
struct ProjectMenu: View {
  @Environment(AppModel.self) private var model
  /// Agents waiting on you, per project (`ProjectAttention`).
  let waitingAgents: [ProjectContext.ID: Int]

  var body: some View {
    let titles = RecentProjects.menuTitles(model.recentProjects)
    let marks = ProjectMenuMark.marks(
      for: model.recentProjects, waitingAgents: waitingAgents,
      unsaved: FileWorkspaceViewModel.projectIDsWithUnsavedEdits)
    ForEach(model.recentProjects) { project in
      // Named by the project alone; the mark's words are its help (`ProjectMenuRow`, QA pass 5 B2).
      ProjectMenuRow(
        title: Self.title(titles[project.id] ?? project.name, isMissing: model.isMissing(project)),
        mark: marks[project.id], isOn: selectionBinding(for: project))
    }
    if !model.recentProjects.isEmpty {
      Divider()
    }
    Button("Open Project…") { model.openProjectViaPanel() }
    if !model.recentProjects.isEmpty {
      Menu("Remove from Recents") {
        ForEach(model.recentProjects) { project in
          Button(titles[project.id] ?? project.name) { model.removeRecent(project) }
        }
      }
    }
  }

  /// A recent project's menu title (`RecentProjects.menuTitles`); a folder that is not there says so.
  static func title(_ name: String, isMissing: Bool) -> String {
    isMissing ? "\(name) — Folder Not Found" : name
  }

  static func waitingText(_ count: Int) -> String {
    ProjectMenuMark.waitingText(count)
  }

  private func selectionBinding(for project: ProjectContext) -> Binding<Bool> {
    Binding(
      get: { model.selection == project.id },
      set: { isOn in if isOn { model.select(project.id) } })
  }
}

/// The toolbar's dot beside the title while an agent waits in another project: an orange dot and the
/// project's name ("2 projects" for more). Its menu switches to one of them. System's orange in every
/// theme: the toolbar is the system's (themes plan A14.1).
struct WaitingElsewhereMenu: View {
  @Environment(AppModel.self) private var model
  let projects: [ProjectContext]
  let waitingAgents: [ProjectContext.ID: Int]

  /// The grid header's status dot size (`SessionCellHeader`).
  private static let dotSize: CGFloat = 8

  var body: some View {
    Menu {
      ForEach(projects) { project in
        Button("\(project.name) — \(ProjectMenu.waitingText(waitingAgents[project.id] ?? 0))") {
          model.select(project.id)
        }
      }
    } label: {
      HStack(spacing: 6) {
        Circle()
          .fill(SystemRoleStyle(.warning))
          .frame(width: Self.dotSize, height: Self.dotSize)
        Text(projects.count == 1 ? projects[0].name : "\(projects.count) projects")
          .lineLimit(1)
      }
    }
    .menuIndicator(.hidden)
    .help("An agent is waiting on you in " + projects.map(\.name).joined(separator: ", "))
    .accessibilityLabel("Waiting in other projects")
    .accessibilityValue(projects.map(\.name).joined(separator: ", "))
  }
}
