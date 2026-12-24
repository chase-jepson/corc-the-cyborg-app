import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionPaneCore
import XCTest

/// core-three A6b–c, I22: a staged successor is a real, running pane that no listing shows until adopt;
/// it leaves staging exactly once.
final class SuccessorStagingTests: XCTestCase {
  private var panes: FakeCLIPanes!
  private let agent = AgentID()

  override func setUpWithError() throws {
    panes = try FakeCLIPanes()
  }

  override func tearDown() {
    panes.close()
  }

  private func ref(_ generation: UInt64) -> AgentRef {
    AgentRef(agentID: agent, generation: Generation(rawValue: generation)!)
  }

  private func staged(_ paneID: UUID, _ successor: AgentRef, after predecessor: AgentRef) -> StagedSuccessor {
    StagedSuccessor(
      record: AgentSessionRecord(
        id: paneID, subscription: .claudePersonal, model: "opus",
        project: ProjectContext(url: URL(fileURLWithPath: "/private/tmp/commandos-i1c-project")), agent: successor),
      predecessor: predecessor, predecessorPaneID: UUID())
  }

  /// ⟲ I22: the hidden successor runs, yet the grid's `panes(projectID:)`, `allPanes` (what the waiting
  /// alerts and the attention dots read), `activeSessionIDs`, `pane(_:)` and the live set skip it; only
  /// `stagedPane` finds it. Once taken for adopt, every listing shows it.
  func testAStagedSuccessorIsInNoListingUntilItIsTaken() throws {
    let staging = SuccessorStaging()
    let collection = AgentPaneCollection(registry: panes.registry, staging: staging)
    let predecessor = try panes.launch(projectID: "p", #"ready(); sleep 30;"#)
    let successorID = UUID()
    try staging.stage(staged(successorID, ref(2), after: ref(1)))
    let successor = try panes.launch(projectID: "p", id: successorID, #"ready(); sleep 30;"#)
    XCTAssertNil(successor.activity.snapshot().exit, "the hidden successor must be a running pane")

    XCTAssertEqual(collection.panes(projectID: "p").map(\.id), [predecessor.id])
    XCTAssertEqual(collection.allPanes.map(\.id), [predecessor.id])
    XCTAssertEqual(collection.activeSessionIDs, [predecessor.id])
    XCTAssertEqual(collection.livePaneIDs, [predecessor.id])
    XCTAssertNil(collection.pane(successorID))
    XCTAssertTrue(collection.stagedPane(successorID) === successor)
    XCTAssertNil(collection.stagedPane(predecessor.id), "a shown pane is not a staged one")

    XCTAssertEqual(staging.take(successorID)?.agent, ref(2))

    XCTAssertEqual(Set(collection.panes(projectID: "p").map(\.id)), [predecessor.id, successorID])
    XCTAssertEqual(collection.activeSessionIDs, [predecessor.id, successorID])
    XCTAssertTrue(collection.pane(successorID) === successor)
    XCTAssertNil(collection.stagedPane(successorID))
  }

  /// ⟲ A staged pane leaves staging once: of an adopt and a discard, one wins; the other finds nothing,
  /// so a discard can never close an adopted pane.
  func testAStagedPaneIsTakenExactlyOnce() throws {
    let staging = SuccessorStaging()
    let id = UUID()
    try staging.stage(staged(id, ref(2), after: ref(1)))

    let first = staging.take(id)
    let second = staging.take(id)

    XCTAssertEqual(first?.paneID, id)
    XCTAssertNil(second)
    XCTAssertFalse(staging.isStaged(id))
  }

  /// One staged pane per generation: a second launch for the same successor is refused.
  func testOneGenerationIsStagedOnce() throws {
    let staging = SuccessorStaging()
    try staging.stage(staged(UUID(), ref(2), after: ref(1)))

    XCTAssertThrowsError(
      try staging.stage(staged(UUID(), ref(2), after: ref(1)))
    ) { XCTAssertEqual($0 as? SuccessorStaging.StageError, .alreadyStaged(ref(2))) }
    XCTAssertEqual(staging.successor(of: ref(2))?.predecessor, ref(1))
    XCTAssertNil(staging.successor(of: ref(3)))
  }
}
