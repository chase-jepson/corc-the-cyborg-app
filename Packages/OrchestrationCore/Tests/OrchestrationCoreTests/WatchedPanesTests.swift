import AgentStateCore
import Foundation
import XCTest
@testable import OrchestrationCore

/// review-f3 B7: the rotation service's exited list keeps only live panes, and each change is told once.
final class WatchedPanesTests: XCTestCase {
  private let (paneA, paneB) = (UUID(), UUID())
  private let agentA = AgentRef(agentID: AgentID(), generation: .first)
  private let agentB = AgentRef(agentID: AgentID(), generation: .first)

  /// ⟲ An exited pane is told once while it stays listed, and forgotten once it closes.
  func testAnExitedPaneIsToldOnceAndForgottenWhenItCloses() {
    var watched = WatchedPanes()

    XCTAssertEqual(watched.update([pane(paneA, agentA, exited: true), pane(paneB, agentB)]).exited, [agentA])
    XCTAssertEqual(watched.update([pane(paneA, agentA, exited: true), pane(paneB, agentB)]).exited, [])
    let closed = watched.update([pane(paneB, agentB)])

    XCTAssertEqual(closed.gone, [agentA])
    XCTAssertEqual(watched.exited, [], "a closed pane's generation is kept for the run")
  }

  func testAGoneAgentIsToldOnce() {
    var watched = WatchedPanes()
    _ = watched.update([pane(paneA, agentA), pane(paneB, agentB)])

    XCTAssertEqual(watched.update([pane(paneB, agentB)]).gone, [agentA])
    XCTAssertEqual(watched.update([pane(paneB, agentB)]).gone, [])
  }

  private func pane(_ id: UUID, _ agent: AgentRef, exited: Bool = false) -> WatchedPanes.Pane {
    WatchedPanes.Pane(id: id, agent: agent, hasExited: exited)
  }
}
