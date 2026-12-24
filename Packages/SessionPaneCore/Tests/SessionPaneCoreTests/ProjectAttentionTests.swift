import XCTest

@testable import SessionPaneCore

/// The project menu's orange dot: a project shows one while any of its agents is Waiting.
final class ProjectAttentionTests: XCTestCase {
  private func pane(_ projectID: String, _ kind: SessionPaneMetadata.Kind, _ status: PaneStatus) -> ProjectAttention.Pane {
    ProjectAttention.Pane(projectID: projectID, kind: kind, status: status)
  }

  func testCountsWaitingAgentsPerProject() {
    let counts = ProjectAttention.waitingAgentCounts([
      pane("/private/tmp/a", .agent, .waiting(sinceNanos: 1)),
      pane("/private/tmp/b", .agent, .waiting(sinceNanos: 2)),
      pane("/private/tmp/a", .agent, .waiting(sinceNanos: 3)),
    ])

    XCTAssertEqual(counts, ["/private/tmp/a": 2, "/private/tmp/b": 1])
  }

  func testWorkingAndExitedAgentsDoNotCount() {
    let counts = ProjectAttention.waitingAgentCounts([
      pane("/private/tmp/a", .agent, .working),
      pane("/private/tmp/a", .agent, .exited(.code(0))),
      pane("/private/tmp/b", .agent, .exited(.code(1))),
    ])

    XCTAssertEqual(counts, [:])
  }

  // Chase ruling 2026-09-27: a shell at its prompt is not waiting on you — even a shell reported as
  // waiting never lights its project.
  func testShellsNeverCount() {
    let counts = ProjectAttention.waitingAgentCounts([
      pane("/private/tmp/a", .shell, .idle(sinceNanos: 1)),
      pane("/private/tmp/a", .shell, .waiting(sinceNanos: 1)),
    ])

    XCTAssertEqual(counts, [:])
  }

  func testOneWaitingAgentLightsItsProjectAmongBusyOnes() {
    let counts = ProjectAttention.waitingAgentCounts([
      pane("/private/tmp/a", .agent, .working),
      pane("/private/tmp/a", .shell, .idle(sinceNanos: 1)),
      pane("/private/tmp/a", .agent, .waiting(sinceNanos: 5)),
      pane("/private/tmp/b", .agent, .working),
    ])

    XCTAssertEqual(counts, ["/private/tmp/a": 1])
  }

  func testNoPanesLightsNothing() {
    XCTAssertEqual(ProjectAttention.waitingAgentCounts([]), [:])
  }

  // MARK: Waiting elsewhere (the toolbar's dot)

  func testWaitingElsewhereLeavesOutTheOpenProject() {
    let elsewhere = ProjectAttention.waitingElsewhere(
      ["/private/tmp/a": 1, "/private/tmp/b": 2], open: "/private/tmp/a",
      order: ["/private/tmp/a", "/private/tmp/b"])

    XCTAssertEqual(elsewhere, ["/private/tmp/b"])
  }

  func testWaitingElsewhereFollowsTheRecentsOrder() {
    let elsewhere = ProjectAttention.waitingElsewhere(
      ["/private/tmp/a": 1, "/private/tmp/b": 1, "/private/tmp/c": 3], open: nil,
      order: ["/private/tmp/c", "/private/tmp/a", "/private/tmp/b"])

    XCTAssertEqual(elsewhere, ["/private/tmp/c", "/private/tmp/a", "/private/tmp/b"])
  }

  /// A project removed from recents cannot be switched to from the menu, so it does not light the dot.
  func testWaitingElsewhereOnlyListsRecentProjects() {
    let elsewhere = ProjectAttention.waitingElsewhere(
      ["/private/tmp/gone": 1], open: "/private/tmp/a", order: ["/private/tmp/a"])

    XCTAssertEqual(elsewhere, [])
  }
}
