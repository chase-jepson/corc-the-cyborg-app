import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// A `--go` that stopped after a change (a failure, a kill) is finished by the next `--go` of the same plan:
/// it goes on from its record against the saved plan, skips each step that is done, and refuses with the
/// record and the step's name where it can't tell. It never says "Nothing was changed." after a write.
final class ProjectMoveResumeTests: XCTestCase {
  private var fixture: MoveFixture!
  private var repo: String { fixture.oldRoot.path }

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  /// Every kind of stored state in the old folder: two message folders (the repo and a subfolder), one
  /// playbook with a run and its held copy, saved sessions.
  private func storeEverything() async throws -> AgentSessionDescriptor {
    let moved = fixture.session(project: repo, worktree: fixture.ownCopy("fix-1", repository: repo))
    try FileManager.default.createDirectory(at: fixture.oldRoot.appendingPathComponent("App"), withIntermediateDirectories: true)
    try fixture.saveSessions([moved, fixture.session(project: repo + "/App")])
    try fixture.messageFolder(for: repo)
    try fixture.messageFolder(for: repo + "/App")
    try fixture.saveStates([fixture.key(repo)])
    try fixture.saveRun(fixture.key(repo), projectFolder: repo, copyPath: fixture.worktrees.path + "/run-1")
    try await fixture.rebuildHeldRunsIndex()
    return moved
  }

  @discardableResult
  private func dryRunAndMove() async throws -> SavedProjectMovePlan {
    let saved = try await fixture.run().dryRun(fixture.move(), savingTo: fixture.planFile())
    try fixture.moveCodeFolder()
    return saved
  }

  /// Everything is where the plan puts it, as a run straight through leaves it.
  private func assertFullyMoved(_ moved: AgentSessionDescriptor, file: StaticString = #filePath, line: UInt = #line) throws {
    let new = fixture.newRoot.path
    let sessions = try AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load()
    XCTAssertEqual(sessions.first { $0.id == moved.id }?.project.url.path, new, file: file, line: line)
    XCTAssertEqual(sessions.first { $0.id == moved.id }?.worktree?.path, fixture.newWorktrees.path + "/fix-1", file: file, line: line)
    let keys = [new, new + "/App"].map { ProjectKey(projectRoot: URL(fileURLWithPath: $0, isDirectory: true)).rawValue }
    XCTAssertEqual(fixture.names(in: fixture.sources.messagesFolder), keys.sorted(), file: file, line: line)
    XCTAssertEqual(fixture.runRecords().map(\.playbook), [fixture.key(new)], file: file, line: line)
    XCTAssertEqual(fixture.runRecords().first?.copy?.worktree.path, fixture.newWorktrees.path + "/run-1", file: file, line: line)
    XCTAssertEqual(PlaybookStateStore(folder: fixture.playbooks).read().states?.entries.map(\.key), [fixture.key(new)], file: file, line: line)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.playbooks.heldRunsFile.path), file: file, line: line)
  }

  /// ⟲ (mutant: `--go` reads only a done record) MUST-2a: a go that re-keyed some of the store and then
  /// failed is finished by the next go, never refused as "the stored data changed … Nothing was changed."
  func testAGoThatFailedAfterAChangeIsFinishedByTheNextGo() async throws {
    let moved = try await storeEverything()
    try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "rewrite")
    await XCTAssertMoveError(.writeFailed("test stop after rewrite", EIO)) { try await stopping.go(savedPlanAt: file) }
    XCTAssertEqual(try fixture.record().result, .failed)

    let outcome = try await fixture.run().go(savedPlanAt: file)

    guard case .done(let record, let residue) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(residue.isClean, "\(residue.problems)")
    XCTAssertEqual(record, try fixture.recordFile())
    let written = try fixture.record()
    XCTAssertEqual(written.result, .done)
    XCTAssertEqual(written.steps.filter { $0.action == "resume" }.count, 1)
    XCTAssertEqual(written.steps.filter { $0.action == "rewrite" }.count, 3, "\(written.steps)")
    try assertFullyMoved(moved)
    let again = try await fixture.run().go(savedPlanAt: file)
    XCTAssertEqual(again, .alreadyDone(record: record))
  }

  /// ⟲ (mutant: a stopped run is planned again from the half-moved store) MUST-2b: a kill right after the
  /// folder renames, before the run records are rewritten. The dry run names the record and its plan (not
  /// "its run.json names another run"); the next go finishes it.
  func testAKillAfterTheFolderRenamesIsFinishedByTheNextGo() async throws {
    let moved = try await storeEverything()
    let saved = try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "move", count: saved.plan.folderMoves.count)
    await XCTAssertMoveError(.writeFailed("test stop after move", EIO)) { try await stopping.go(savedPlanAt: file) }
    try fixture.markKilled()
    let record = try fixture.recordFile().path
    let dryRunFile = fixture.planFile("again.json")
    let move = try fixture.move()
    let run = fixture.run()

    await XCTAssertMoveError(.unfinishedRun(record, file.path)) { try await run.dryRun(move, savingTo: dryRunFile) }
    let outcome = try await run.go(savedPlanAt: file)

    guard case .done = outcome else { return XCTFail("\(outcome)") }
    try assertFullyMoved(moved)
  }

  /// ⟲ (mutant: a step that is done is made again) a kill between a step and its line in the record: the
  /// next go finds the step done, records it as found, and goes on.
  func testAStepDoneButNotRecordedIsSkipped() async throws {
    let moved = try await storeEverything()
    try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "move")
    await XCTAssertMoveError(.writeFailed("test stop after move", EIO)) { try await stopping.go(savedPlanAt: file) }
    try fixture.markKilled(dropping: 1)
    XCTAssertEqual(try fixture.record().steps.filter { $0.action == "move" }.count, 0)

    let outcome = try await fixture.run().go(savedPlanAt: file)

    guard case .done = outcome else { return XCTFail("\(outcome)") }
    let steps = try fixture.record().steps
    XCTAssertEqual(steps.filter { $0.action == "move" && $0.detail == "found done" }.count, 1, "\(steps)")
    try assertFullyMoved(moved)
  }

  /// ⟲ (mutant: an unknown state is made anyway) a file that is neither as planned nor re-keyed refuses with
  /// the record and the step's name, and is left as it is.
  func testAStepThatIsNeitherToDoNorDoneRefusesWithTheRecordAndTheStep() async throws {
    _ = try await storeEverything()
    try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "rewrite")
    await XCTAssertMoveError(.writeFailed("test stop after rewrite", EIO)) { try await stopping.go(savedPlanAt: file) }
    let other = [fixture.session(project: "/private/tmp/elsewhere")]
    try fixture.saveSessions(other)
    let record = try fixture.recordFile().path

    await XCTAssertMoveError(
      .cannotResume(record, "re-key agent-sessions.json", "agent-sessions.json is neither as planned nor re-keyed")
    ) { try await self.fixture.run().go(savedPlanAt: file) }
    XCTAssertEqual(try AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load(), other)
    XCTAssertEqual(try fixture.record().result, .failed)
  }

  /// A step the record lists that is no longer done (a folder moved back by hand) refuses too.
  func testARecordedStepThatIsNoLongerDoneRefuses() async throws {
    _ = try await storeEverything()
    let saved = try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "move")
    await XCTAssertMoveError(.writeFailed("test stop after move", EIO)) { try await stopping.go(savedPlanAt: file) }
    let first = try XCTUnwrap(fixture.record().steps.first { $0.action == "move" })
    XCTAssertEqual(rename(fixture.sources.url(first.detail).path, fixture.sources.url(first.path).path), 0)
    let record = try fixture.recordFile().path
    let name = "rename \(first.path)"
    XCTAssertTrue(saved.plan.folderMoves.contains { $0.relativeFrom == first.path })

    await XCTAssertMoveError(.cannotResume(record, name, "the record says it was done, but it is not")) {
      try await self.fixture.run().go(savedPlanAt: file)
    }
  }

  /// ⟲ (mutant: a cut-short backup is "neither") a kill while a backup was written leaves part of it: the file
  /// itself is still as planned, so the next go writes the backup again and goes on.
  func testABackupCutShortByAKillIsMadeAgain() async throws {
    let moved = try await storeEverything()
    let saved = try await dryRunAndMove()
    let file = fixture.planFile()
    let stopping = fixture.run(stoppingAfter: "backup")
    await XCTAssertMoveError(.writeFailed("test stop after backup", EIO)) { try await stopping.go(savedPlanAt: file) }
    try fixture.markKilled()
    let run = try XCTUnwrap(saved.plan.fileChanges.first { $0.kind == .runRecord })
    let stamp = ProjectMoveFiles.stamp(Date(timeIntervalSince1970: 1_800_000_000))
    let partial = fixture.sources.url(run.path + ProjectMoveFiles.backupInfix + stamp)
    try Data("{\"runID\":".utf8).write(to: partial)

    let outcome = try await fixture.run().go(savedPlanAt: file)

    guard case .done = outcome else { return XCTFail("\(outcome)") }
    try assertFullyMoved(moved)
    let backup = fixture.sources.url(run.pathAfter + ProjectMoveFiles.backupInfix + stamp)
    XCTAssertEqual(try StoredProjectState.sha256(of: backup), run.sha256)
  }

  /// ⟲ (mutant: a done record is enough) after a run to the end, old paths stored again (the app was started
  /// on the old folder) are not "already done".
  func testADoneRunWithOldPathsStoredAgainSaysSo() async throws {
    _ = try await storeEverything()
    try await dryRunAndMove()
    let file = fixture.planFile()
    _ = try await fixture.run().go(savedPlanAt: file)
    let record = try fixture.recordFile().path
    var sessions = try AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load()
    sessions.append(fixture.session(project: repo + "/Packages"))
    try fixture.saveSessions(sessions)

    await XCTAssertMoveError(.oldStateBack(record)) { try await self.fixture.run().go(savedPlanAt: file) }
  }

  /// Another plan's run that did not end is finished first: a go of this plan refuses, naming it.
  func testAnotherPlansUnfinishedRunIsRefused() async throws {
    _ = try await storeEverything()
    try await dryRunAndMove()
    let folder = fixture.data.appendingPathComponent(ProjectMoveRecord.folderName, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stray = folder.appendingPathComponent("move-20260101-000000.json")
    let json = #"{"format":"corc-project-move-record","planSHA256":"x","planFile":"/private/tmp/other.json","oldRoot":"/a","newRoot":"/b","stamp":"20260101-000000","steps":[],"result":"running"}"#
    try Data(json.utf8).write(to: stray)
    let file = fixture.planFile()
    let before = fixture.snapshot()

    await XCTAssertMoveError(.unfinishedRun(stray.path, "/private/tmp/other.json")) {
      try await self.fixture.run().go(savedPlanAt: file)
    }
    XCTAssertEqual(fixture.snapshot(), before)
  }

  /// ⟲ (mutant: the made-up EIO back) L-5: a store that refuses a write says why (the owner's own words).
  func testAStoreThatFailsSaysWhy() async throws {
    _ = try await storeEverything()
    try await dryRunAndMove()
    let file = fixture.planFile()
    let data = fixture.data.path
    let rewrites = Counter()
    // After the run record and the Playbooks state, the data folder can't take the saved sessions' new file.
    let run = ProjectMoveRun(
      sources: fixture.sources, identity: StubIdentity.same, now: { Date(timeIntervalSince1970: 1_800_000_000) },
      afterStep: { (step: String) throws(ProjectMoveError) in
        if step == "rewrite", rewrites.next() == 2 { chmod(data, 0o500) }
      })
    defer { chmod(data, 0o700) }

    do throws(ProjectMoveError) {
      _ = try await run.go(savedPlanAt: file)
      XCTFail("the saved sessions can't be written")
    } catch {
      guard case .storeFailed(let path, let reason) = error else { return XCTFail("\(error)") }
      XCTAssertEqual(path, "agent-sessions.json")
      XCTAssertTrue(reason.localizedCaseInsensitiveContains("permission"), reason)
      XCTAssertFalse(error.description.contains(String(cString: strerror(EIO))), error.description)
    }
  }
}
