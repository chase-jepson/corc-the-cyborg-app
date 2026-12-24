import CommandOSShell
import Foundation
import XCTest

/// review-tabs MED-1: a project you are not looking at can hold unsaved edits (its tabs are kept), so
/// the project menu marks it — beside the orange "agent waiting" dot — and VoiceOver says which.
final class ProjectMenuMarkTests: XCTestCase {
  private let projects = ["a", "b", "c", "d"].map { ProjectContext(url: URL(fileURLWithPath: "/private/tmp/\($0)")) }

  func testOnlyProjectsWithAgentsWaitingOrUnsavedEditsAreMarked() {
    let marks = ProjectMenuMark.marks(
      for: projects, waitingAgents: [projects[0].id: 2, projects[3].id: 0], unsaved: [projects[1].id, projects[0].id])

    XCTAssertEqual(
      marks,
      [
        projects[0].id: ProjectMenuMark(waitingAgents: 2, hasUnsavedEdits: true),
        projects[1].id: ProjectMenuMark(waitingAgents: 0, hasUnsavedEdits: true),
      ])
  }

  func testAProjectThatIsNotARecentIsNotMarked() {
    let elsewhere = ProjectContext(url: URL(fileURLWithPath: "/private/tmp/elsewhere"))

    XCTAssertEqual(ProjectMenuMark.marks(for: projects, waitingAgents: [elsewhere.id: 1], unsaved: [elsewhere.id]), [:])
  }

  /// The item's help says what the dots mean (QA pass 5 B2: the item keeps the project's name).
  func testTheHelpSaysWhatTheMarkMeans() {
    XCTAssertEqual(
      ProjectMenuMark(waitingAgents: 0, hasUnsavedEdits: true).help, "This project's tabs have unsaved changes.")
    XCTAssertEqual(ProjectMenuMark(waitingAgents: 1, hasUnsavedEdits: false).help, "An agent is waiting on you.")
    XCTAssertEqual(
      ProjectMenuMark(waitingAgents: 3, hasUnsavedEdits: true).help,
      "3 agents are waiting on you. This project's tabs have unsaved changes.")
  }
}
