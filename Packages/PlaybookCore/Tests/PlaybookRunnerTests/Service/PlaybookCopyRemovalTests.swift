import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// Review L7: a kept playbook copy removed from a second CommandOS's Worktrees sheet (a Debug build
/// next to the installed app). Only the scheduler lock holder writes run records, and the first
/// CommandOS keeps the lock for its whole life.
@MainActor
final class PlaybookCopyRemovalTests: XCTestCase {
  private var fixture: ServiceFixture!

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  /// A finished run that kept its copy, saved under `lock`.
  private func keptRun(_ key: PlaybookKey, project: URL, lock: SchedulerLockHandle) throws -> PlaybookRunRecord {
    let runID = try fixture.runStore.makeRun(for: key, startedAt: ServiceFixture.monday7am, holding: lock)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: project.path, trigger: .runNow, slot: nil,
      startedAt: ServiceFixture.monday7am)
    record.copy = PlaybookRunCopy(
      ownerID: UUID(), worktree: ServiceSteps.copy(for: project, id: key.id), status: .kept(reason: "Fence breach: x"))
    record = record.finished(PlaybookRunOutcome(.failed(reason: "x")), at: ServiceFixture.monday7am, pausedItself: false)
    try fixture.runStore.save(record, holding: lock)
    return record
  }

  /// ⟲ What happens when a second CommandOS removes the copy anyway (as before L7: the removal came
  /// first, the mark after): the mark is refused and the run still says it kept the copy for as long
  /// as the first CommandOS runs. The next lock holder's launch sweep finds the copy gone (no folder,
  /// git doesn't list it) and marks it removed; before the repair it stayed "kept" for good.
  func testASecondCommandOSCantMarkARemovedCopyAndTheNextLockHolderRepairsIt() async throws {
    let project = try fixture.project("app", playbooks: ["b": "manual"])
    let key = fixture.key("b", in: project)
    let first = fixture.makeEngine()
    let second = fixture.makeEngine()
    await first.start()
    await second.start()
    let kept = try keptRun(key, project: project, lock: try XCTUnwrap(first.lock))
    let path = try XCTUnwrap(kept.copy?.worktree.path)

    do {
      try await second.markCopyRemoved(at: path)
      XCTFail("a CommandOS without the scheduler lock wrote a run record")
    } catch {
      XCTAssertEqual(error as? PlaybookServiceError, .schedulerElsewhere)
    }
    XCTAssertEqual(try fixture.runStore.record(for: key, runID: kept.runID)?.copy?.status, kept.copy?.status)

    let heldWhileTheFirstRuns = try await second.heldCopies()
    XCTAssertEqual(heldWhileTheFirstRuns.map(\.record.runID), [kept.runID])

    first.lock?.release()  // the first CommandOS quit; the second takes over and sweeps
    let tookOver = await second.acquireLock()
    XCTAssertNotNil(tookOver)
    XCTAssertEqual(try fixture.runStore.record(for: key, runID: kept.runID)?.copy?.status, .removedLater)
    let held = try await second.heldCopies()
    XCTAssertEqual(held, [])
  }

  /// ⟲ Only the CommandOS that can record a removal says so: the Worktrees sheet asks before it
  /// removes a playbook's copy, and a second CommandOS refuses with the plain reason instead of
  /// leaving a run that says "kept" with no copy. Once the first quits, the second can.
  func testOnlyTheSchedulerLockHolderMayRecordACopyRemoval() async throws {
    _ = try fixture.project("app", playbooks: ["b": "manual"])
    let first = fixture.makeEngine()
    let second = fixture.makeEngine()
    await first.start()
    await second.start()

    let firstBlocker = await first.copyRemovalBlocker()
    let secondBlocker = await second.copyRemovalBlocker()
    XCTAssertNil(firstBlocker)
    XCTAssertEqual(secondBlocker, .schedulerElsewhere)

    first.lock?.release()
    let afterQuit = await second.copyRemovalBlocker()
    XCTAssertNil(afterQuit)
    XCTAssertTrue(second.lock?.isHeld == true, "the taken-over lock is kept, not taken and let go")
  }

  /// ⟲ Each cause says itself (review LOW-3): quitting is not "another CommandOS", and neither is a
  /// lock that can't be taken.
  func testACopyRemovalBlockerNamesItsCause() async throws {
    _ = try fixture.project("app", playbooks: ["b": "manual"])
    let first = fixture.makeEngine()
    let second = fixture.makeEngine()
    await first.start()
    await second.start()
    second.beginQuit()
    let quitting = await second.copyRemovalBlocker()
    XCTAssertEqual(quitting, .quitting)

    let broken = try ServiceFixture()
    defer { broken.remove() }
    try FileManager.default.createDirectory(at: broken.folder.url, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: broken.folder.lockFile, withDestinationURL: broken.scratch.url("elsewhere"))
    let engine = broken.makeEngine()
    await engine.start()
    let lockFailed = await engine.copyRemovalBlocker()
    guard case .lockFailed(let why)? = lockFailed else { return XCTFail("\(String(describing: lockFailed))") }
    XCTAssertFalse(why.isEmpty)
    XCTAssertNotEqual(PlaybookCopyRemovalBlocker.quitting.reason, PlaybookCopyRemovalBlocker.schedulerElsewhere.reason)
    XCTAssertTrue(lockFailed?.refusal.hasSuffix("Nothing was removed.") == true)
  }

  /// ⟲ The scheduler's read of the held copies (Git panel, Worktrees sheet) rebuilds an index it can't
  /// trust in the background (review LOW-1), so the next reads are cheap again.
  func testTheLockHoldersHeldCopiesReadRebuildsAnUntrustedIndex() async throws {
    let project = try fixture.project("app", playbooks: ["b": "manual"])
    let key = fixture.key("b", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    // A run folder made by a CommandOS that doesn't keep the index.
    let runID = "2026-09-28-070000-zz00"
    let run = try fixture.runStore.runFolder(for: key, runID: runID)
    try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
    let record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: project.path, trigger: .runNow, slot: nil,
      startedAt: ServiceFixture.monday7am
    ).finished(PlaybookRunOutcome(.timedOut), at: ServiceFixture.monday7am, pausedItself: false)
    try PlaybookJSON.encoder().encode(record).write(to: run.appendingPathComponent("run.json"))
    XCTAssertNil(fixture.runStore.trustedHeldRunIndex())

    _ = try await engine.heldCopies()

    let deadline = Date().addingTimeInterval(5)
    while fixture.runStore.trustedHeldRunIndex() == nil, Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNotNil(fixture.runStore.trustedHeldRunIndex(), "the holder's read left the index untrusted")
  }

  /// ⟲ Review MED-2: showing a report marks its run read with the store's write lock taken OFF the main
  /// actor: while another writer holds the lock, the main actor keeps running.
  func testMarkReadWaitsForTheStoreOffTheMainActor() async throws {
    let project = try fixture.project("app", playbooks: ["b": "manual"])
    let key = fixture.key("b", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let lock = try XCTUnwrap(engine.lock)
    let runID = try fixture.runStore.makeRun(for: key, startedAt: ServiceFixture.monday7am, holding: lock)
    let record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: project.path, trigger: .runNow, slot: nil,
      startedAt: ServiceFixture.monday7am
    ).finished(PlaybookRunOutcome(.timedOut), at: ServiceFixture.monday7am, pausedItself: false)
    try fixture.runStore.save(record, holding: lock)
    let held = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let released = Flag()
    let folder = fixture.folder
    Thread.detachNewThread {
      try? lock.write(in: folder) {
        held.signal()
        _ = release.wait(timeout: .now() + 10)
        released.set(true)
      }
    }
    XCTAssertEqual(held.wait(timeout: .now() + 5), .success)

    let marking = Task { try await engine.markRead(key, runID: runID) }
    try await Task.sleep(for: .milliseconds(200))

    XCTAssertFalse(released.value, "the main actor waited on the store's write lock")
    release.signal()
    try await marking.value
    XCTAssertEqual(try fixture.runStore.record(for: key, runID: runID)?.isUnread, false)
  }

  /// ⟲ The sheet's decision: a playbook run's copy is blocked, with its cause, when this CommandOS
  /// can't mark it removed; a saved session's copy, or a playbook copy this CommandOS can mark, goes
  /// ahead.
  func testTheSheetRefusesAPlaybookCopysRemovalOnlyWhenItCantMarkIt() {
    let session = UUID()
    let playbookOwner = UUID()
    let joined = JoinedCopyOwnership.join(
      savedEntries: [], savedProjectAgentIDs: [session], liveAgentIDs: [],
      playbookCopies: [
        PlaybookCopyOwnership(
          recorded: RecordedCopy(
            path: "/private/tmp/r.worktrees/playbook-b", branch: "cos/playbook-b", baseCommit: "a", baseBranch: "main",
            agentIDs: [playbookOwner]),
          ownerID: playbookOwner, projectID: "/private/tmp/r", isInUse: false)
      ], projectID: "/private/tmp/r")

    XCTAssertEqual(joined.removalBlocker(agentIDs: [playbookOwner], recording: .quitting), .quitting)
    XCTAssertEqual(
      joined.removalBlocker(agentIDs: [session, playbookOwner], recording: .schedulerElsewhere), .schedulerElsewhere)
    XCTAssertNil(joined.removalBlocker(agentIDs: [playbookOwner], recording: nil))
    XCTAssertNil(joined.removalBlocker(agentIDs: [session], recording: .schedulerElsewhere))
    XCTAssertNil(joined.removalBlocker(agentIDs: [], recording: .schedulerElsewhere))
  }
}

/// Review L7 repair: the launch sweep marks a kept copy that is gone as removed — and only when it is
/// surely gone.
final class GoneKeptCopyTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var lock: SchedulerLockHandle!
  private var store: PlaybookRunStore!
  private let key = FakeRunSteps.key

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    store = PlaybookRunStore(folder: folder)
  }

  override func tearDownWithError() throws {
    lock?.release()
    scratch?.remove()
  }

  /// A finished run that kept its copy at `copy` (a folder under the scratch folder).
  private func keptRun(_ copy: String) throws -> PlaybookRunRecord {
    let path = scratch.url(copy).path
    let worktree = CreatedWorktree(
      path: path, branch: "cos/playbook-security", baseCommit: String(repeating: "a", count: 40), baseBranch: "main",
      launchDirectory: path, repositoryToplevel: scratch.url("repo").path)
    let runID = try store.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 1_000), holding: lock)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 1_000))
    record.copy = PlaybookRunCopy(ownerID: UUID(), worktree: worktree, status: .kept(reason: "Fence breach: x"))
    record = record.finished(PlaybookRunOutcome(.stopped), at: Date(timeIntervalSince1970: 2_000), pausedItself: false)
    try store.save(record, holding: lock)
    return record
  }

  private func status(_ record: PlaybookRunRecord) throws -> PlaybookCopyStatus? {
    try store.record(for: key, runID: record.runID)?.copy?.status
  }

  private func sweep(_ copies: FakeCopies) async -> LaunchSweepResult {
    await LaunchSweep.sweep(
      holding: lock, copies: copies, now: { Date(timeIntervalSince1970: 9_000) },
      socketDirectory: scratch.url("cc-socks").path)
  }

  /// ⟲ No folder and git doesn't list it: the run now says its kept copy was removed, it leaves the
  /// held copies, and its branch is left alone.
  func testAKeptCopyThatIsGoneIsMarkedRemovedAtTheLaunchSweep() async throws {
    let gone = try keptRun("repo.worktrees/playbook-security")
    let copies = FakeCopies()
    copies.listed = false

    let result = await sweep(copies)

    XCTAssertEqual(try status(gone), .removedLater)
    XCTAssertEqual(try PlaybookHeldCopies.read(from: store, state: PlaybookStateStore(folder: folder).read()), [])
    XCTAssertNotNil(store.trustedHeldRunIndex(), "the repair left the held-runs index untrusted")
    XCTAssertEqual(HeldRunIndex.read(folder.heldRunsFile).index?.runs, [], "the repaired run is still in the index")
    XCTAssertFalse(copies.log.contains("deleteLeftoverBranch"))
    XCTAssertEqual(result.notes.filter { $0.contains("kept copy is gone") }.count, 1)
  }

  /// ⟲ Any doubt keeps it kept: the folder is there, git still lists it, or git can't say.
  func testAKeptCopyStaysKeptUnlessItIsSurelyGone() async throws {
    let present = try keptRun("repo.worktrees/playbook-present")
    try FileManager.default.createDirectory(atPath: try XCTUnwrap(present.copy?.worktree.path), withIntermediateDirectories: true)
    let notListed = FakeCopies()
    notListed.listed = false
    _ = await sweep(notListed)
    XCTAssertEqual(try status(present), present.copy?.status, "a copy whose folder is there")

    let stillListed = try keptRun("repo.worktrees/playbook-listed")
    _ = await sweep(FakeCopies())
    XCTAssertEqual(try status(stillListed), stillListed.copy?.status, "a copy git still lists")

    let unsure = try keptRun("repo.worktrees/playbook-unsure")
    let failing = FakeCopies()
    failing.listingFails = true
    _ = await sweep(failing)
    XCTAssertEqual(try status(unsure), unsure.copy?.status, "a copy git can't say about")
  }
}
