import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PB3 #1, #7, #8 (plan §3.10 library scan, O7, O9): the scan across recents and what it changes in
/// state, the rows the window lists, the copies the Worktrees sheet must treat as recorded, and Add
/// Starter's never-overwrite.
@MainActor
final class PlaybookLibraryServiceTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  private func row(_ engine: PlaybookEngine, _ key: PlaybookKey) -> PlaybookRowSnapshot? {
    engine.snapshot.projects.flatMap(\.rows).first { $0.key == key }
  }

  // MARK: Scan (PB3 #1)

  /// ⟲ The scan reads every recent: a new playbook starts Off; a deleted one stays listed as Missing;
  /// an On playbook whose spend lines changed turns Needs review (D9) — and none of it runs.
  func testTheScanTurnsNewOffGoneMissingAndChangedNeedsReview() async throws {
    let first = try fixture.project("one", playbooks: ["security": "daily 08:00", "docs": "daily 09:00"])
    let second = try fixture.project("two", playbooks: ["arch": "weekly mon 08:00"])
    let security = fixture.key("security", in: first)
    let docs = fixture.key("docs", in: first)
    let arch = fixture.key("arch", in: second)
    let engine = fixture.makeEngine()
    await engine.start()
    XCTAssertEqual(engine.snapshot.projects.count, 2)
    for key in [security, docs, arch] {
      XCTAssertEqual(fixture.record(key)?.mode, .off)
      XCTAssertEqual(row(engine, key)?.chip, .off)
    }

    try await engine.turnOn(security)
    try await engine.turnOn(arch)
    try fixture.writePlaybook("security", schedule: "daily 10:00", in: first)
    try FileManager.default.removeItem(at: first.appendingPathComponent(".commandos/playbooks/docs"))
    try fixture.writePlaybook("new", schedule: "manual", in: second)
    await engine.scanNow()

    XCTAssertEqual(fixture.record(security)?.mode, .needsReview)
    XCTAssertEqual(row(engine, security)?.chip, .needsReview)
    XCTAssertEqual(fixture.record(docs)?.isMissing, true)
    XCTAssertEqual(row(engine, docs)?.chip, .missing, "a gone playbook vanished from the list")
    XCTAssertNil(row(engine, docs)?.definition)
    XCTAssertEqual(fixture.record(fixture.key("new", in: second))?.mode, .off)
    XCTAssertEqual(fixture.record(arch)?.mode, .on)
    XCTAssertNotNil(engine.snapshot.lastScanned)
    XCTAssertTrue(fixture.requests.isEmpty)
  }

  /// A recent opened through a link keeps the path it was opened by (the app finds its project by
  /// it), while keys and the scan use the real folder; a run's record names the folder as opened.
  func testAProjectOpenedThroughALinkKeepsItsOpenedPath() async throws {
    let project = try fixture.project("real", playbooks: ["a": "manual"])
    let link = fixture.scratch.url("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
    fixture.recents = [link]
    let engine = fixture.makeEngine()
    await engine.start()

    XCTAssertEqual(engine.snapshot.projects.first?.openedFolder, link)
    XCTAssertEqual(engine.snapshot.projects.first?.folder.path, PathIdentity.canonical(project.path))
    let key = fixture.key("a", in: project)
    try await engine.runNow(key)
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.runs(key).first?.projectFolder, link.path)
  }

  /// Rows: next run only for an On playbook this CommandOS schedules; an Invalid one shows why.
  func testRowsShowNextRunAndWhyAPlaybookIsInvalid() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00", "manual": "manual"])
    try fixture.writePlaybook("broken", schedule: "hourly", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let security = fixture.key("security", in: project)
    XCTAssertNil(row(engine, security)?.nextRun)

    try await engine.turnOn(security)
    XCTAssertEqual(row(engine, security)?.nextRun, monday7.plus(hours: 1))
    XCTAssertNil(row(engine, fixture.key("manual", in: project))?.nextRun)
    let broken = row(engine, fixture.key("broken", in: project))
    XCTAssertEqual(broken?.chip, .invalid)
    XCTAssertNotNil(broken?.problem)
    do {
      try await engine.runNow(fixture.key("broken", in: project))
      XCTFail("an invalid playbook ran")
    } catch {
      guard case .cannotRun = error as? PlaybookServiceError else { return XCTFail("\(error)") }
    }
  }

  /// A state file CommandOS can't read blocks every run and control until Move Aside; it is never
  /// overwritten, and after Move Aside every playbook reads Off.
  func testAnUnreadableStateBlocksRunsUntilMovedAside() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    try FileManager.default.createDirectory(at: fixture.folder.url, withIntermediateDirectories: true)
    try Data("{ not json".utf8).write(to: fixture.folder.stateFile)
    let engine = fixture.makeEngine()
    await engine.start()

    XCTAssertNotNil(engine.snapshot.unreadableState)
    do {
      try await engine.runNow(key)
      XCTFail("ran with an unreadable state")
    } catch {}
    XCTAssertEqual(try Data(contentsOf: fixture.folder.stateFile), Data("{ not json".utf8))

    try await engine.moveStateAside()
    XCTAssertNil(engine.snapshot.unreadableState)
    XCTAssertEqual(fixture.record(key)?.mode, .off)
    let aside = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.url.path)
      .filter { $0.hasPrefix("state.json.unreadable-") }
    XCTAssertEqual(aside.count, 1)
  }

  // MARK: Own copies (PB3 #7, O7)

  private func copyRecord(
    _ key: PlaybookKey, project: URL, status: PlaybookCopyStatus, lock: SchedulerLockHandle, running: Bool = false
  ) throws -> (PlaybookRunRecord, PlaybookRunCopy) {
    let runID = try fixture.runStore.makeRun(for: key, startedAt: monday7, holding: lock)
    let copy = PlaybookRunCopy(ownerID: UUID(), worktree: ServiceSteps.copy(for: project, id: key.id), status: status)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: project.path, trigger: .runNow, slot: nil, startedAt: monday7)
    record.copy = copy
    if !running { record = record.finished(PlaybookRunOutcome(.failed(reason: "x")), at: monday7, pausedItself: false) }
    try fixture.runStore.save(record, holding: lock)
    return (record, copy)
  }

  /// ⟲ The copies a playbook run holds (running, locked) or kept are listed for the Worktrees sheet —
  /// from every run record, the running one flagged from `state.json`; a removed one is not; and
  /// marking a kept one removed takes it off the list.
  func testHeldCopiesListRunningAndKeptCopiesAndMarkingRemovesAKeptOne() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual", "b": "manual", "c": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()
    let lock = try XCTUnwrap(engine.lock)
    let (running, runningCopy) = try copyRecord(fixture.key("a", in: project), project: project, status: .inUse, lock: lock, running: true)
    let (_, keptCopy) = try copyRecord(fixture.key("b", in: project), project: project, status: .kept(reason: "Fence breach: x"), lock: lock)
    _ = try copyRecord(fixture.key("c", in: project), project: project, status: .removed, lock: lock)
    try fixture.stateStore.update(holding: lock) { states in
      states.setting(PlaybookRecord.discovered.startingRun(id: running.runID, trigger: .runNow, dayKey: "d"), for: running.playbook)
    }

    let held = try await engine.heldCopies()
    XCTAssertEqual(Set(held.map(\.copy.ownerID)), [runningCopy.ownerID, keptCopy.ownerID])
    XCTAssertEqual(held.first { $0.copy.ownerID == runningCopy.ownerID }?.isRunning, true)
    XCTAssertEqual(held.first { $0.copy.ownerID == keptCopy.ownerID }?.isRunning, false)

    try await engine.markCopyRemoved(at: keptCopy.worktree.path)
    let after = try await engine.heldCopies()
    XCTAssertEqual(after.map(\.copy.ownerID), [runningCopy.ownerID])
  }

  /// A damaged run record could name a kept copy: the listing throws (the sheet then owns nothing). A
  /// run folder with no `run.json` names no copy and does not.
  func testADamagedRunRecordThrowsButAFolderWithNoRecordDoesNot() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let lock = try XCTUnwrap(engine.lock)
    _ = try fixture.runStore.makeRun(for: key, startedAt: monday7, holding: lock)
    let held = try await engine.heldCopies()
    XCTAssertEqual(held, [])

    let damaged = try fixture.runStore.makeRun(for: key, startedAt: monday7.plus(seconds: 1), holding: lock)
    try Data("{".utf8).write(to: fixture.runStore.runFolder(for: key, runID: damaged).appendingPathComponent("run.json"))
    do {
      _ = try await engine.heldCopies()
      XCTFail("a damaged run record was skipped")
    } catch {}
  }

  /// ⟲ O7: a RUNNING playbook copy's owner joins the live agent ids (its lock is then live, never
  /// stale, so neither the sheet nor `WorktreeRemover` offers it for removal); the project's copies
  /// count as its own; either source unreadable → nothing is owned.
  func testTheJoinMakesARunningCopysLockLiveAndCountsTheProjectsCopies() {
    let saved = RecordedCopy(path: "/private/tmp/r.worktrees/fix", branch: "cos/fix", baseCommit: "a", baseBranch: "main", agentIDs: [UUID()])
    let running = PlaybookCopyOwnership(
      recorded: RecordedCopy(path: "/private/tmp/r.worktrees/playbook-a", branch: "cos/playbook-a", baseCommit: "a", baseBranch: "main", agentIDs: [UUID()]),
      ownerID: UUID(), projectID: "/private/tmp/r", isInUse: true)
    let kept = PlaybookCopyOwnership(
      recorded: RecordedCopy(path: "/private/tmp/r.worktrees/playbook-b", branch: "cos/playbook-b", baseCommit: "a", baseBranch: "main", agentIDs: [UUID()]),
      ownerID: UUID(), projectID: "/private/tmp/other", isInUse: false)
    let live = UUID()

    let joined = JoinedCopyOwnership.join(
      savedEntries: [saved], savedProjectAgentIDs: [saved.agentIDs[0]], liveAgentIDs: [live],
      playbookCopies: [running, kept], projectID: "/private/tmp/r")
    guard case .loaded(let copies) = joined.recorded else { return XCTFail("\(joined.recorded)") }
    XCTAssertEqual(copies.map(\.path), [saved.path, running.recorded.path, kept.recorded.path])
    XCTAssertEqual(joined.liveAgentIDs, [live, running.ownerID])
    XCTAssertEqual(joined.projectAgentIDs, [saved.agentIDs[0], running.ownerID])
    XCTAssertEqual(joined.playbookOwnerIDs, [running.ownerID, kept.ownerID])

    let unreadable = JoinedCopyOwnership.join(
      savedEntries: [saved], savedProjectAgentIDs: [], liveAgentIDs: [], playbookCopies: nil, projectID: "/private/tmp/r")
    XCTAssertEqual(unreadable.recorded, .unreadable)
    XCTAssertEqual(
      JoinedCopyOwnership.join(
        savedEntries: nil, savedProjectAgentIDs: [], liveAgentIDs: [], playbookCopies: [running], projectID: "x"
      ).recorded, .unreadable)
  }

  // MARK: Add Starter (PB3 #8, O9)

  /// ⟲ Add Starter writes only folders that are not there and never overwrites: Chase's own
  /// `security` playbook stays byte for byte; the others are added; a second add adds nothing.
  func testAddStartersNeverOverwritesAFolderThatIsThere() async throws {
    let project = try fixture.project("app", playbooks: [:])
    let mine = "---\nrole: My own reviewer\nschedule: manual\n---\nMine.\n"
    try fixture.scratch.write(mine, to: project.appendingPathComponent(".commandos/playbooks/security/PLAYBOOK.md"))
    let engine = fixture.makeEngine()
    await engine.start()

    let options = try await engine.starterOptions(for: project)
    XCTAssertEqual(options.map(\.id), StarterPlaybooks.ids)
    XCTAssertEqual(options.filter(\.isAlreadyThere).map(\.id), ["security"])

    let added = try await engine.addStarters(StarterPlaybooks.ids, to: project)
    XCTAssertEqual(added.map(\.lastPathComponent), ["architecture-scalability", "new-engineer-review", "docs-drift"])
    XCTAssertEqual(
      try String(contentsOf: project.appendingPathComponent(".commandos/playbooks/security/PLAYBOOK.md"), encoding: .utf8), mine)
    let starters = try StarterPlaybooks.bundled()
    for folder in added {
      let written = try Data(contentsOf: folder.appendingPathComponent("PLAYBOOK.md"))
      XCTAssertEqual(written, starters.first { $0.id == folder.lastPathComponent }?.contents)
    }
    for id in StarterPlaybooks.ids {
      XCTAssertEqual(fixture.record(fixture.key(id, in: project))?.mode, .off, "\(id) did not start Off")
    }

    let again = try await engine.addStarters(StarterPlaybooks.ids, to: project)
    XCTAssertEqual(again, [])
    XCTAssertEqual(
      try String(contentsOf: project.appendingPathComponent(".commandos/playbooks/security/PLAYBOOK.md"), encoding: .utf8), mine)
  }

  /// A linked `.commandos` folder would send the starters somewhere else: refused, nothing written.
  func testAddStartersRefusesALinkedPlaybooksFolder() throws {
    let project = try fixture.project("app", playbooks: [:])
    let elsewhere = fixture.scratch.url("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: project.appendingPathComponent(".commandos"), withDestinationURL: elsewhere)
    let starters = try StarterPlaybooks.bundled()

    XCTAssertThrowsError(try StarterPlaybookWriter.add(["security"], starters: starters, to: project))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
  }
}
