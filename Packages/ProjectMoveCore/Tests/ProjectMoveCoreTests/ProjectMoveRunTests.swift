import AgentStateCore
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// MV1 #2, #4, #5: the dry run saves the plan and changes nothing else; `--go` recomputes and refuses a
/// different hash, then refuses a running app, a missing new folder, another repository and an old folder
/// that is still there; it backs up, rewrites atomically, records each step, and a second run changes nothing.
final class ProjectMoveRunTests: XCTestCase {
  private var fixture: MoveFixture!
  private var repo: String { fixture.oldRoot.path }

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture?.remove() }

  /// Every kind of stored state, in the old folder and outside it.
  private func storeEverything() async throws -> (moved: AgentSessionDescriptor, elsewhere: AgentSessionDescriptor) {
    let moved = fixture.session(project: repo, worktree: fixture.ownCopy("fix-1", repository: repo))
    let elsewhere = fixture.session(project: fixture.lanes.path + "/mv1-wt")
    try fixture.saveSessions([moved, elsewhere])
    try fixture.messageFolder(for: repo)
    try fixture.messageFolder(for: fixture.lanes.path + "/mv1-wt")
    try fixture.saveStates([fixture.key(repo)])
    try fixture.saveRun(fixture.key(repo), projectFolder: repo, copyPath: fixture.worktrees.path + "/run-1")
    try await fixture.rebuildHeldRunsIndex()
    return (moved, elsewhere)
  }

  @discardableResult
  private func dryRun() async throws -> SavedProjectMovePlan {
    try await fixture.run().dryRun(fixture.move(), savingTo: fixture.planFile())
  }

  // MARK: The dry run

  func testTheDryRunSavesThePlanWithItsHashAndChangesNothingElse() async throws {
    _ = try await storeEverything()
    let before = fixture.snapshot()

    let saved = try await dryRun()

    XCTAssertEqual(fixture.snapshot(), before)
    let read = try SavedProjectMovePlan.read(from: fixture.planFile())
    XCTAssertEqual(read, saved)
    XCTAssertEqual(read.sha256, saved.plan.sha256)
    XCTAssertEqual(read.repositoryRootCommits, [MoveFixture.rootCommit])
    XCTAssertEqual(ProjectMoveFiles.mode(of: fixture.planFile()), 0o600)
  }

  func testTheDryRunRefusesWithoutTheOldFolderOrWithTheNewOne() async throws {
    let run = fixture.run()
    let move = try fixture.move()
    let file = fixture.planFile()
    try FileManager.default.createDirectory(at: fixture.newRoot, withIntermediateDirectories: true)
    await XCTAssertMoveError(.newFolderAlreadyThere(fixture.newRoot.path)) { try await run.dryRun(move, savingTo: file) }

    try FileManager.default.removeItem(at: fixture.newRoot)
    try FileManager.default.removeItem(at: fixture.oldRoot)
    await XCTAssertMoveError(.oldFolderMissing(repo)) { try await run.dryRun(move, savingTo: file) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  // MARK: The hash (B4)

  /// ⟲ (mutant: `--go` without the hash check) a store changed after the dry run refuses before any change.
  func testGoRefusesWhenTheStoreChangedSinceTheDryRun() async throws {
    _ = try await storeEverything()
    try await dryRun()
    try fixture.saveSessions([fixture.session(project: repo + "/Packages")])
    try fixture.moveCodeFolder()
    let before = fixture.snapshot()
    let run = fixture.run()
    let file = fixture.planFile()

    await XCTAssertMoveError(.planChanged) { try await run.go(savedPlanAt: file) }
    XCTAssertEqual(fixture.snapshot(), before)
  }

  func testAnEditedPlanFileIsRefused() async throws {
    _ = try await storeEverything()
    try await dryRun()
    let file = fixture.planFile()
    let text = try String(contentsOf: file, encoding: .utf8)
    try text.replacingOccurrences(of: "corc-the-cyborg.worktrees", with: "elsewhere.worktrees")
      .write(to: file, atomically: false, encoding: .utf8)
    let run = fixture.run()

    await XCTAssertMoveError(.planFileUnreadable(file.path, "its hash does not match its plan")) {
      try await run.go(savedPlanAt: file)
    }
  }

  // MARK: The execution state

  /// ⟲ (mutant: no check of the app's lock) a held `run/agent.lock` or `playbooks/scheduler.lock` refuses.
  func testGoRefusesWhileTheAppHoldsItsLocks() async throws {
    _ = try await storeEverything()
    try await dryRun()
    try fixture.moveCodeFolder()
    let layout = try AgentDataLayout(dataFolder: fixture.data)
    try layout.makeRunFolder()
    let run = fixture.run()
    let file = fixture.planFile()

    let bridge = try XCTUnwrap(try WriterLock.tryAcquire(layout.bridgeLockFile))
    await XCTAssertMoveError(.appRunning("run/agent.lock")) { try await run.go(savedPlanAt: file) }
    bridge.release()

    let scheduler = try XCTUnwrap(try SchedulerLock.tryAcquire(in: fixture.playbooks))
    await XCTAssertMoveError(.appRunning("playbooks/scheduler.lock")) { try await run.go(savedPlanAt: file) }
    scheduler.release()
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.oldRoot.path) == false)
    XCTAssertEqual(ProjectMoveRecord.folderName, "migration")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.data.appendingPathComponent("migration").path))
  }

  func testTheDryRunRefusesWhileTheAppHoldsItsLock() async throws {
    let layout = try AgentDataLayout(dataFolder: fixture.data)
    try layout.makeRunFolder()
    let bridge = try XCTUnwrap(try WriterLock.tryAcquire(layout.bridgeLockFile))
    defer { bridge.release() }
    let run = fixture.run()
    let move = try fixture.move()
    let file = fixture.planFile()

    await XCTAssertMoveError(.appRunning("run/agent.lock")) { try await run.dryRun(move, savingTo: file) }
  }

  /// ⟲ (mutant: no ledger lock check) a message ledger with a writer refuses: its folder can't move under it.
  func testAMessageLedgerInUseRefuses() async throws {
    try fixture.saveSessions([fixture.session(project: repo)])
    try fixture.messageFolder(for: repo)
    let layout = try AgentDataLayout(dataFolder: fixture.data)
    let key = ProjectKey(projectRoot: URL(fileURLWithPath: repo, isDirectory: true))
    let writer = try XCTUnwrap(try WriterLock.tryAcquire(layout.ledgerLockFile(key)))
    defer { writer.release() }
    let run = fixture.run()
    let move = try fixture.move()
    let file = fixture.planFile()

    await XCTAssertMoveError(.ledgerInUse("messages/\(key.rawValue)/ledger.lock")) { try await run.dryRun(move, savingTo: file) }
  }

  /// ⟲ (mutant: the writer checked only after the files changed) planned defaults with no writer refuse first.
  func testPlannedDefaultsWithoutAWriterRefuseBeforeAnyChange() async throws {
    _ = try await storeEverything()
    let defaults = ProjectMoveDefaults(
      projectPaths: [repo], changes: [ProjectMoveDefaultsChange(key: "commandos.lastOpenProjectPath", before: repo, after: "x")])
    try await fixture.run().dryRun(fixture.move(), defaults: defaults, savingTo: fixture.planFile())
    try fixture.moveCodeFolder()
    let before = fixture.snapshot()
    let run = fixture.run()
    let file = fixture.planFile()

    await XCTAssertMoveError(.defaultsFailed("no writer for 1 planned change(s)")) {
      try await run.go(savedPlanAt: file, defaults: defaults)
    }
    XCTAssertEqual(fixture.snapshot(), before)
  }

  /// The defaults writer runs after the files, and its export goes through the residue scan.
  func testTheDefaultsWriterGetsThePlannedChangesAndItsExportIsScanned() async throws {
    _ = try await storeEverything()
    let change = ProjectMoveDefaultsChange(key: "commandos.lastOpenProjectPath", before: repo, after: fixture.newRoot.path)
    let defaults = ProjectMoveDefaults(projectPaths: [repo], changes: [change])
    try await fixture.run().dryRun(fixture.move(), defaults: defaults, savingTo: fixture.planFile())
    try fixture.moveCodeFolder()
    let stale = FakeDefaults(export: "<string>\(repo)</string>")
    let file = fixture.planFile()
    let run = fixture.run()

    await XCTAssertMoveError(.residueFound(["The settings of Corc the Cyborg still name an old path or key."])) {
      try await run.go(savedPlanAt: file, defaults: defaults, defaultsWriter: stale)
    }
    XCTAssertEqual(stale.written, [[change]])
  }

  /// ⟲ (mutant: no folder checks) the old folder still there, the new one missing, another repository.
  func testGoRefusesUntilTheCodeFolderHasMovedAndIsTheSameRepository() async throws {
    _ = try await storeEverything()
    try await dryRun()
    let file = fixture.planFile()
    let before = fixture.snapshot()

    await XCTAssertMoveError(.oldFolderStillThere(repo)) { try await self.fixture.run().go(savedPlanAt: file) }

    try FileManager.default.removeItem(at: fixture.oldRoot)
    try FileManager.default.removeItem(at: fixture.worktrees)
    await XCTAssertMoveError(.newFolderMissing(fixture.newRoot.path)) { try await self.fixture.run().go(savedPlanAt: file) }

    try FileManager.default.createDirectory(at: fixture.newRoot, withIntermediateDirectories: true)
    let other = StubIdentity { _ in [String(repeating: "b", count: 40)] }
    await XCTAssertMoveError(.differentRepository(fixture.newRoot.path)) {
      try await self.fixture.run(identity: other).go(savedPlanAt: file)
    }
    XCTAssertEqual(fixture.snapshot(), before)
  }

  // MARK: The changes

  /// ⟲ (mutants: no backup; `held-runs.json` rewritten instead of deleted) the whole re-key, end to end.
  func testGoReKeysEverythingWithBackupsAndARecord() async throws {
    let (moved, elsewhere) = try await storeEverything()
    let saved = try await dryRun()
    let sessionsBefore = try XCTUnwrap(try StoredProjectState.contents(of: fixture.sources.sessionsFile))
    try fixture.moveCodeFolder()

    let outcome = try await fixture.run().go(savedPlanAt: fixture.planFile())

    guard case .done(let recordFile, let residue) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(residue.isClean, "\(residue.problems)")
    let new = fixture.newRoot.path
    // Saved sessions, through their store.
    let sessions = try AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load()
    let rekeyed = try XCTUnwrap(sessions.first { $0.id == moved.id })
    XCTAssertEqual(rekeyed.project.url.path, new)
    XCTAssertEqual(rekeyed.project.name, "corc-the-cyborg")
    XCTAssertEqual(rekeyed.worktree?.path, fixture.newWorktrees.path + "/fix-1")
    XCTAssertEqual(rekeyed.worktree?.repositoryToplevel, new)
    XCTAssertEqual(rekeyed.conversation, moved.conversation)
    XCTAssertEqual(rekeyed.nameOrdinal, 2)
    XCTAssertEqual(rekeyed.agentID, moved.agentID)
    XCTAssertEqual(sessions.first { $0.id == elsewhere.id }, elsewhere)
    // Message ledgers.
    let newMessageKey = ProjectKey(projectRoot: URL(fileURLWithPath: new, isDirectory: true)).rawValue
    let laneKey = ProjectKey(projectRoot: URL(fileURLWithPath: fixture.lanes.path + "/mv1-wt", isDirectory: true)).rawValue
    XCTAssertEqual(fixture.names(in: fixture.sources.messagesFolder), [laneKey, newMessageKey].sorted())
    // Playbooks: the folder, the run record, the state, the index.
    let newKey = fixture.key(new)
    XCTAssertTrue(fixture.names(in: fixture.playbooks.url).contains(PlaybookDataFolder.projectKey(for: newKey)))
    let record = try XCTUnwrap(fixture.runRecords().first)
    XCTAssertEqual(record.playbook, newKey)
    XCTAssertEqual(record.projectFolder, new)
    XCTAssertEqual(record.copy?.worktree.path, fixture.newWorktrees.path + "/run-1")
    XCTAssertEqual(record.copy?.worktree.repositoryToplevel, new)
    XCTAssertEqual(record.copy?.keptReason, "Fence breach: \(fixture.worktrees.path)/run-1/App changed")
    XCTAssertEqual(PlaybookStateStore(folder: fixture.playbooks).read().states?.entries.map(\.key), [newKey])
    XCTAssertEqual(PlaybookStateStore(folder: fixture.playbooks).read().states?.record(for: newKey)?.approvedSpendHash, "h")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.playbooks.heldRunsFile.path))
    // Backups beside each file, and the record of every step.
    let stamp = ProjectMoveFiles.stamp(Date(timeIntervalSince1970: 1_800_000_000))
    let backup = URL(fileURLWithPath: fixture.sources.sessionsFile.path + ".before-move-" + stamp)
    XCTAssertEqual(try StoredProjectState.contents(of: backup), sessionsBefore)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.playbooks.stateFile.path + ".before-move-" + stamp))
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.playbooks.heldRunsFile.path + ".before-move-" + stamp))
    let written = try JSONDecoder().decode(ProjectMoveRecord.self, from: Data(contentsOf: recordFile))
    XCTAssertEqual(written.result, .done)
    XCTAssertEqual(written.planSHA256, saved.sha256)
    XCTAssertEqual(written.steps.filter { $0.action == "backup" }.count, 3)
    XCTAssertEqual(written.steps.filter { $0.action == "move" }.count, 2)
    XCTAssertEqual(written.steps.filter { $0.action == "delete" }.map(\.path), ["playbooks/held-runs.json"])
    XCTAssertEqual(recordFile.lastPathComponent, "move-\(stamp).json")
  }

  /// ⟲ (mutant: a run that changes things again) a second `--go` of the same plan, and a fresh plan of what is
  /// stored now, find nothing old and change nothing.
  func testASecondRunChangesNothing() async throws {
    _ = try await storeEverything()
    try await dryRun()
    try fixture.moveCodeFolder()
    _ = try await fixture.run().go(savedPlanAt: fixture.planFile())
    let after = fixture.snapshot()

    let again = try await fixture.run().go(savedPlanAt: fixture.planFile())

    guard case .alreadyDone = again else { return XCTFail("\(again)") }
    XCTAssertEqual(fixture.snapshot(), after)
    XCTAssertTrue(try ProjectMovePlanner.plan(fixture.move(), sources: fixture.sources).isEmpty)
  }

  /// The launch sweep's rebuild, after the move, names only the new keys (B2).
  func testTheHeldRunsIndexRebuiltAfterTheMoveNamesTheNewKeys() async throws {
    _ = try await storeEverything()
    let saved = try await dryRun()
    try fixture.moveCodeFolder()
    _ = try await fixture.run().go(savedPlanAt: fixture.planFile())

    try await fixture.rebuildHeldRunsIndex()

    let index = try XCTUnwrap(try StoredProjectState.contents(of: fixture.playbooks.heldRunsFile))
    let text = String(decoding: index, as: UTF8.self)
    XCTAssertTrue(text.contains(PlaybookDataFolder.projectKey(for: fixture.key(fixture.newRoot.path))), text)
    for old in saved.plan.oldKeys { XCTAssertFalse(text.contains(old.key), old.key) }
  }

  /// A rewrite keeps the file's mode, and leaves no temporary file behind.
  func testRewrittenFilesKeepTheirModeAndLeaveNoTemporaryFile() async throws {
    _ = try await storeEverything()
    chmod(fixture.sources.sessionsFile.path, 0o640)
    try await dryRun()
    try fixture.moveCodeFolder()

    _ = try await fixture.run().go(savedPlanAt: fixture.planFile())

    XCTAssertEqual(ProjectMoveFiles.mode(of: fixture.sources.sessionsFile), 0o640)
    XCTAssertEqual(fixture.names(in: fixture.data).filter { $0.contains(".move-") }, [])
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: fixture.data.path).filter { $0.hasPrefix(".move-") }, [])
  }

  /// The real git: the root commits of a repository made here.
  func testGitNamesTheRootCommit() async throws {
    let git = TestGit(home: fixture.root)
    try await git.run(["init", "-q", "-b", "main"], in: fixture.oldRoot)
    try await git.run(["commit", "-q", "--allow-empty", "-m", "first"], in: fixture.oldRoot)
    let head = try await git.output(["rev-parse", "HEAD"], in: fixture.oldRoot)

    let commits = try await GitRepositoryIdentity(environment: git.environment).rootCommits(of: fixture.oldRoot)

    XCTAssertEqual(commits, [head])
    do throws(ProjectMoveError) {
      _ = try await GitRepositoryIdentity(environment: git.environment).rootCommits(of: fixture.newRoot)
      XCTFail("a folder that is not there has no root commit")
    } catch {
      guard case .repositoryUnreadable(let path, _) = error else { return XCTFail("\(error)") }
      XCTAssertEqual(path, fixture.newRoot.path)
    }
  }
}

/// The App's defaults, faked: records what it was asked to write and returns a set export.
final class FakeDefaults: ProjectMoveDefaultsWriting, @unchecked Sendable {
  let export: String
  private let lock = NSLock()
  private var calls: [[ProjectMoveDefaultsChange]] = []

  init(export: String) { self.export = export }

  var written: [[ProjectMoveDefaultsChange]] { lock.withLock { calls } }

  func write(_ changes: [ProjectMoveDefaultsChange]) throws -> String {
    lock.withLock { calls.append(changes) }
    return export
  }
}
