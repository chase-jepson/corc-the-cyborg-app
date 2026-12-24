import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// MV1 #1: the plan's keys are the owners' own: `ProjectKey(projectRoot:)` (AgentStateCore),
/// `PlaybookDataFolder.projectKey(for:)` (PlaybookCore), and the saved sessions as their store reads them
/// (SessionPaneCore). The fixtures make every stored folder through those owners too, so a re-key with a
/// hand-copied formula goes red the moment an owner changes, and one that calls the owner does not.
final class OwnerKeyTests: XCTestCase {
  private var fixture: MoveFixture!

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  /// ⟲ (mutant: a hand-copied `ProjectKey` formula, against an owner whose key length changed)
  func testTheMessageKeysAreTheOwnersProjectKeys() throws {
    let repo = fixture.oldRoot.path
    try fixture.saveSessions([fixture.session(project: repo)])
    let stored = try fixture.messageFolder(for: repo)
    let move = try fixture.move()

    let plan = try ProjectMovePlanner.plan(move, sources: fixture.sources)

    let old = ProjectKey(projectRoot: URL(fileURLWithPath: repo, isDirectory: true)).rawValue
    let new = ProjectKey(projectRoot: URL(fileURLWithPath: fixture.newRoot.path, isDirectory: true)).rawValue
    XCTAssertEqual(stored.lastPathComponent, old)
    XCTAssertEqual(plan.folderMoves.filter { $0.kind == .messages }.map(\.from), [old])
    XCTAssertEqual(plan.folderMoves.filter { $0.kind == .messages }.map(\.to), [new])
    XCTAssertEqual(plan.missingFolders.filter { $0.kind == .messages }, [])
  }

  /// ⟲ (mutant: a hand-copied `PlaybookDataFolder.projectKey` formula, against an owner whose hash length
  /// changed)
  func testThePlaybookKeysAreTheOwnersProjectKeys() throws {
    let key = fixture.key(fixture.oldRoot.path, subpath: "Packages/X")
    try fixture.saveStates([key])
    try fixture.saveRun(key)
    let move = try fixture.move()

    let plan = try ProjectMovePlanner.plan(move, sources: fixture.sources)

    let new = PlaybookKey(repository: fixture.newRoot.path, projectSubpath: "Packages/X", id: "security")
    let playbooks = plan.folderMoves.filter { $0.kind == .playbooks }
    XCTAssertEqual(playbooks.map(\.from), [PlaybookDataFolder.projectKey(for: key)])
    XCTAssertEqual(playbooks.map(\.to), [PlaybookDataFolder.projectKey(for: new)])
    XCTAssertEqual(fixture.names(in: fixture.playbooks.url).filter { !$0.hasSuffix(".lock") && !$0.hasSuffix(".json") },
      [PlaybookDataFolder.projectKey(for: key)])
  }

  /// The saved sessions are read through their store: a file it refuses refuses the plan.
  func testSavedSessionsTheStoreRefusesRefuseThePlan() async throws {
    try Data(#"{"schemaVersion":99,"descriptors":[]}"#.utf8).write(to: fixture.sources.sessionsFile)
    let move = try fixture.move()
    let sources = fixture.sources

    await XCTAssertMoveError(
      .unreadableSessions(String(describing: AgentSessionDescriptorStoreError.unsupportedSchemaVersion(99)))
    ) { try ProjectMovePlanner.plan(move, sources: sources) }
  }
}
