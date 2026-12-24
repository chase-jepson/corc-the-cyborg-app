import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// MV1 #2: every item of §4.12's list, planned from what is stored, before anything moves.
final class ProjectMovePlannerTests: XCTestCase {
  private var fixture: MoveFixture!
  private var repo: String { fixture.oldRoot.path }

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  private func plan(_ defaults: ProjectMoveDefaults = .none) throws -> ProjectMovePlan {
    try ProjectMovePlanner.plan(fixture.move(), sources: fixture.sources, defaults: defaults)
  }

  private func fields(_ plan: ProjectMovePlan, _ kind: ProjectMoveFileKind) -> [String: String] {
    Dictionary(uniqueKeysWithValues: plan.fileChanges.filter { $0.kind == kind }.flatMap(\.fields).map { ($0.field, $0.after) })
  }

  /// ⟲ (mutant: a run record field left out) `playbook`, `projectFolder` and the copy's `path`,
  /// `launchDirectory` and `repositoryToplevel` (B1); the record moves with its playbook folder.
  func testARunRecordIsReKeyedInEveryPathField() throws {
    let key = fixture.key(repo)
    let file = try fixture.saveRun(key, projectFolder: repo + "/App", copyPath: fixture.worktrees.path + "/run-1")

    let plan = try plan()

    let change = try XCTUnwrap(plan.fileChanges.first { $0.kind == .runRecord })
    let new = fixture.newRoot.path
    XCTAssertEqual(fields(plan, .runRecord), [
      "playbook.repository": new, "projectFolder": new + "/App",
      "copy.worktree.path": fixture.newWorktrees.path + "/run-1",
      "copy.worktree.launchDirectory": fixture.newWorktrees.path + "/run-1",
      "copy.worktree.repositoryToplevel": new,
    ])
    XCTAssertEqual(change.path, fixture.sources.relative(file))
    let newKey = PlaybookDataFolder.projectKey(for: fixture.key(new))
    XCTAssertTrue(change.pathAfter.hasPrefix("playbooks/\(newKey)/security/runs/"), change.pathAfter)
  }

  /// ⟲ (mutant: `state.json` left out) every record's key; the record itself (its approval) comes along.
  func testThePlaybookStateIsReKeyed() throws {
    try fixture.saveStates([fixture.key(repo), fixture.key("/private/tmp/elsewhere", id: "other")])

    let plan = try plan()

    let old = PlaybookDataFolder.projectKey(for: fixture.key(repo))
    XCTAssertEqual(fields(plan, .playbookState), ["\(old)/security key.repository": fixture.newRoot.path])
  }

  /// ⟲ (mutant: a saved session field left out) the project, its name when it was the folder's own, and the
  /// own copy's three paths; a session elsewhere is not touched.
  func testSavedSessionsAreReKeyed() throws {
    let moved = fixture.session(project: repo, worktree: fixture.ownCopy("fix-1", repository: repo))
    let named = fixture.session(project: repo, name: "My name")
    let elsewhere = fixture.session(project: fixture.lanes.path + "/mv1-wt")
    try fixture.saveSessions([moved, named, elsewhere])

    let plan = try plan()

    let id = moved.id.uuidString
    let copy = fixture.newWorktrees.path + "/fix-1"
    XCTAssertEqual(fields(plan, .savedSessions), [
      "\(id) project.url": fixture.newRoot.path, "\(id) project.name": "corc-the-cyborg",
      "\(id) worktree.path": copy, "\(id) worktree.launchDirectory": copy + "/App",
      "\(id) worktree.repositoryToplevel": fixture.newRoot.path,
      "\(named.id.uuidString) project.url": fixture.newRoot.path,
    ])
  }

  /// ⟲ (mutant: `held-runs.json` kept) the index is planned for deletion, never a rewrite (B2).
  func testTheHeldRunsIndexIsPlannedForDeletion() async throws {
    try fixture.saveRun(fixture.key(repo), copyPath: fixture.worktrees.path + "/run-1")
    try await fixture.rebuildHeldRunsIndex()

    let plan = try plan()

    XCTAssertEqual(plan.heldRunsIndexSHA256, try StoredProjectState.sha256(of: fixture.playbooks.heldRunsFile))
    XCTAssertFalse(plan.fileChanges.contains { $0.path.hasSuffix(PlaybookDataFolder.heldRunsFileName) })
  }

  /// ⟲ (mutant: keys recomputed from the move's path string) a playbook stored under the older lowercase
  /// spelling has its folder under THAT spelling's key; the plan finds it from the stored key.
  func testOldKeysComeFromTheStoredSpelling() throws {
    let lower = fixture.root.path + "/parent/command-os"
    let stored = fixture.key(lower)
    try fixture.saveStates([stored])
    try fixture.saveRun(stored)

    let plan = try plan()

    XCTAssertNotEqual(PlaybookDataFolder.projectKey(for: stored), PlaybookDataFolder.projectKey(for: fixture.key(repo)))
    XCTAssertEqual(plan.folderMoves.filter { $0.kind == .playbooks }.map(\.from), [PlaybookDataFolder.projectKey(for: stored)])
    XCTAssertEqual(plan.missingFolders.filter { $0.kind == .playbooks }, [])
  }

  /// An old key with no folder is listed, not guessed.
  func testAKeyWithNoFolderIsListed() throws {
    try fixture.saveSessions([fixture.session(project: repo + "/App")])

    let plan = try plan()

    let key = ProjectKey(projectRoot: URL(fileURLWithPath: repo + "/App", isDirectory: true)).rawValue
    XCTAssertEqual(plan.missingFolders, [ProjectMoveMissingFolder(kind: .messages, key: key, projects: [repo + "/App"])])
    XCTAssertEqual(plan.folderMoves, [])
  }

  /// The defaults' recents name projects too: their message folders move, and their changes are in the hash.
  func testTheDefaultsAddProjectsAndChanges() throws {
    try fixture.messageFolder(for: repo)
    let change = ProjectMoveDefaultsChange(key: "commandos.recentProjectPaths", before: "[\"\(repo)\"]", after: "[\"x\"]")

    let plain = try plan()
    let withDefaults = try plan(ProjectMoveDefaults(projectPaths: [repo], changes: [change]))

    XCTAssertEqual(plain.folderMoves, [])
    XCTAssertEqual(withDefaults.folderMoves.map(\.kind), [.messages])
    XCTAssertEqual(withDefaults.defaults, [change])
    XCTAssertNotEqual(plain.sha256, withDefaults.sha256)
  }

  func testTwoStoredSpellingsWithTwoFoldersAreRefused() async throws {
    let lower = fixture.key(fixture.root.path + "/parent/command-os")
    try fixture.saveStates([lower])
    try fixture.saveRun(lower)
    try fixture.saveRun(fixture.key(repo))
    let move = try fixture.move()
    let sources = fixture.sources
    let target = PlaybookDataFolder.projectKey(for: fixture.key(fixture.newRoot.path))

    await XCTAssertMoveError(
      .twoFoldersOneKey(
        target,
        ["playbooks/" + PlaybookDataFolder.projectKey(for: fixture.key(repo)),
          "playbooks/" + PlaybookDataFolder.projectKey(for: lower)].sorted())
    ) { try ProjectMovePlanner.plan(move, sources: sources) }
  }

  func testANewKeyFolderThatIsAlreadyThereIsRefused() async throws {
    try fixture.saveSessions([fixture.session(project: repo)])
    try fixture.messageFolder(for: repo)
    let taken = try fixture.messageFolder(for: fixture.newRoot.path)
    let move = try fixture.move()
    let sources = fixture.sources

    await XCTAssertMoveError(.newKeyFolderExists("messages/" + taken.lastPathComponent)) {
      try ProjectMovePlanner.plan(move, sources: sources)
    }
  }

  func testARunRecordThatCannotBeReadIsRefusedAndAFolderWithNoneIsNoted() async throws {
    let file = try fixture.saveRun(fixture.key(repo))
    let empty = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("2026-01-01-000000-abcd")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

    let noted = try plan()
    XCTAssertEqual(noted.notes, ["A run folder has no run record and moves as it is: \(fixture.sources.relative(empty))."])

    try Data("{".utf8).write(to: file)
    let move = try fixture.move()
    let sources = fixture.sources
    await XCTAssertMoveError(.unreadableRun(fixture.sources.relative(file.deletingLastPathComponent()), "it is damaged")) {
      try ProjectMovePlanner.plan(move, sources: sources)
    }
  }

  func testNothingStoredInTheOldFolderIsAnEmptyPlan() throws {
    try fixture.saveSessions([fixture.session(project: fixture.lanes.path + "/mv1-wt")])
    try fixture.messageFolder(for: fixture.lanes.path + "/mv1-wt")

    XCTAssertTrue(try plan().isEmpty)
  }
}
