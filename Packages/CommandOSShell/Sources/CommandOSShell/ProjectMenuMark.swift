/// What the project menu shows beside a recent project: an orange dot while agents wait on you there,
/// a gray dot while its editor tabs hold unsaved edits. Each project keeps its tabs, unsaved edits
/// included, while Corc runs (owner ruling 2026-10-01), and those edits live nowhere else until
/// saved: without a mark, a project you are not looking at could hold them for days unnoticed.
public struct ProjectMenuMark: Equatable, Sendable {
  public let waitingAgents: Int
  public let hasUnsavedEdits: Bool

  public init(waitingAgents: Int, hasUnsavedEdits: Bool) {
    self.waitingAgents = waitingAgents
    self.hasUnsavedEdits = hasUnsavedEdits
  }

  public var isEmpty: Bool { waitingAgents <= 0 && !hasUnsavedEdits }

  /// What the mark means, as the menu item's help: its tooltip, which VoiceOver reads after the
  /// project's name (`ProjectMenuRow`). The waiting agents, then the unsaved changes.
  public var help: String {
    [waitingAgents > 0 ? Self.waitingText(waitingAgents) + "." : nil, hasUnsavedEdits ? Self.unsavedText : nil]
      .compactMap { $0 }
      .joined(separator: " ")
  }

  public static let unsavedText = "This project's tabs have unsaved changes."

  public static func waitingText(_ count: Int) -> String {
    count == 1 ? "An agent is waiting on you" : "\(count) agents are waiting on you"
  }

  /// The mark of each recent project that has one.
  public static func marks(
    for projects: [ProjectContext], waitingAgents: [ProjectContext.ID: Int], unsaved: Set<ProjectContext.ID>
  ) -> [ProjectContext.ID: ProjectMenuMark] {
    var marks: [ProjectContext.ID: ProjectMenuMark] = [:]
    for project in projects {
      let mark = ProjectMenuMark(
        waitingAgents: waitingAgents[project.id] ?? 0, hasUnsavedEdits: unsaved.contains(project.id))
      if !mark.isEmpty { marks[project.id] = mark }
    }
    return marks
  }
}
