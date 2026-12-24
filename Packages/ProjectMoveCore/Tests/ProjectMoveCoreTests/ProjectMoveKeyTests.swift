import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// The message keys: `ProjectKey` resolves a path on disk, so the dry run makes the old keys while the old
/// folder is there and the plan carries them; `--go` never makes one again from a path that is gone, and
/// checks each new key with the owner once the new folder is there. And the lanes' folder is listed.
final class ProjectMoveKeyTests: XCTestCase {
  private var fixture: MoveFixture!
  private var repo: String { fixture.oldRoot.path }

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  private func key(_ path: String) -> String { ProjectKey(projectRoot: URL(fileURLWithPath: path, isDirectory: true)).rawValue }

  /// ⟲ (mutant: `--go` makes the old keys again) a stored root spelled otherwise than the disk (the Mac's
  /// `~/projects` and `~/Projects`, here the code folder's own name in capitals): its ledger folder has the
  /// disk spelling's key, and once the folder moved the stored spelling would get another one.
  func testAStoredRootSpelledOtherwiseThanTheDiskKeepsItsKey() async throws {
    let app = fixture.oldRoot.appendingPathComponent("App", isDirectory: true)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    let stored = fixture.root.path + "/parent/COMMAND-OS/App"
    try fixture.saveSessions([fixture.session(project: stored)])
    let folder = try fixture.messageFolder(for: stored)
    XCTAssertEqual(folder.lastPathComponent, key(app.path), "ProjectKey resolves the disk spelling")
    let saved = try await fixture.run().dryRun(fixture.move(), savingTo: fixture.planFile())
    XCTAssertEqual(saved.plan.messageKeys.map(\.old), [key(app.path)])
    try fixture.moveCodeFolder()
    XCTAssertNotEqual(key(stored), key(app.path), "once moved, the stored spelling gets another key")

    let outcome = try await fixture.run().go(savedPlanAt: fixture.planFile())

    guard case .done(_, let residue) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(residue.isClean, "\(residue.problems)")
    let moved = try XCTUnwrap(AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load().first)
    XCTAssertEqual(fixture.names(in: fixture.sources.messagesFolder), [key(moved.project.url.path)])
  }

  /// ⟲ (mutant: the new key foreseen from the stored spelling) a stored root whose part inside the code
  /// folder is spelled otherwise than the disk (`app`, the folder `App`): the app will make its key from the
  /// moved folder on disk, and the ledger folder lands there.
  func testTheNewKeyIsForeseenFromTheDiskSpelling() async throws {
    let app = fixture.oldRoot.appendingPathComponent("App", isDirectory: true)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try fixture.saveSessions([fixture.session(project: repo + "/app")])
    try fixture.messageFolder(for: repo + "/app")
    try await fixture.run().dryRun(fixture.move(), savingTo: fixture.planFile())
    try fixture.moveCodeFolder()

    let outcome = try await fixture.run().go(savedPlanAt: fixture.planFile())

    guard case .done = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(fixture.names(in: fixture.sources.messagesFolder), [key(fixture.newRoot.path + "/app")])
    XCTAssertEqual(key(fixture.newRoot.path + "/app"), key(fixture.newRoot.path + "/App"))
  }

  /// ⟲ (mutant: no check of the new keys) a stored root that resolves elsewhere once moved (here a link made
  /// after the dry run) would have its ledger looked for under another key: refused before any change.
  func testANewKeyTheOwnerMakesOtherwiseRefusesBeforeAnyChange() async throws {
    let stored = repo + "/link"
    try fixture.saveSessions([fixture.session(project: stored)])
    try fixture.messageFolder(for: stored)
    try await fixture.run().dryRun(fixture.move(), savingTo: fixture.planFile())
    try fixture.moveCodeFolder()
    let elsewhere = fixture.root.appendingPathComponent("elsewhere", isDirectory: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: fixture.newRoot.path + "/link", withDestinationPath: elsewhere.path)
    let before = fixture.snapshot()
    let file = fixture.planFile()

    await XCTAssertMoveError(.newKeyDiffers(stored)) { try await self.fixture.run().go(savedPlanAt: file) }
    XCTAssertEqual(fixture.snapshot(), before)
  }

  /// Q5: what is stored in the lanes' folder moves with it, not re-keyed: the plan lists it.
  func testWhatIsStoredInTheLanesFolderIsListed() throws {
    let lane = fixture.lanes.path + "/mv1-wt"
    try fixture.saveSessions([fixture.session(project: lane), fixture.session(project: repo)])
    try fixture.messageFolder(for: lane)
    try fixture.saveStates([fixture.key(lane, id: "lane")])
    let defaults = ProjectMoveDefaults(projectPaths: [lane + "/App"], changes: [])

    let plan = try ProjectMovePlanner.plan(fixture.move(), sources: fixture.sources, defaults: defaults)

    XCTAssertEqual(plan.leftBehind, [
      ProjectMoveLeftBehind(kind: .playbook, project: lane),
      ProjectMoveLeftBehind(kind: .recentProject, project: lane + "/App"),
      ProjectMoveLeftBehind(kind: .savedSession, project: lane),
    ])
    XCTAssertFalse(plan.folderMoves.contains { $0.projects.contains(lane) })
  }

  /// ⟲ (mutant: "changed after the plan was checked") L-5: a run record whose re-key can't be made exactly
  /// says so: nothing about it changed.
  func testARunRecordThatCannotBeReKeyedExactlySaysSo() throws {
    try fixture.saveRun(fixture.key(repo), projectFolder: repo)
    let record = try XCTUnwrap(fixture.runRecords().first)
    let wrong = [ProjectMoveFieldChange(field: "projectFolder", before: "/private/tmp/elsewhere", after: fixture.newRoot.path)]

    do throws(ProjectMoveError) {
      _ = try RunRecordRekey.rewritten(record, wrong, file: "run.json")
      XCTFail("a field that does not hold its planned value can't be re-keyed")
    } catch {
      XCTAssertEqual(error, .rekeyNotExact("run.json"))
    }
  }

  /// L-5: a data folder the layout can't use says so, not "is not a full path".
  func testADataFolderTheLayoutRefusesSaysWhy() async throws {
    let sources = ProjectMoveSources(dataFolder: URL(fileURLWithPath: fixture.root.path + "/data/../data2"))
    let run = ProjectMoveRun(sources: sources, identity: StubIdentity.same)
    let move = try fixture.move()
    let file = fixture.planFile()

    do throws(ProjectMoveError) {
      try await run.dryRun(move, savingTo: file)
      XCTFail("a data folder with .. in it is refused")
    } catch {
      guard case .dataFolderUnusable(let path, _) = error else { return XCTFail("\(error)") }
      XCTAssertEqual(path, fixture.root.path + "/data/../data2")
    }
  }
}
