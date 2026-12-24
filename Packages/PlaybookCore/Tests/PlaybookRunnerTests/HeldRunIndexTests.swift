import Darwin
import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// Review L5 (PB3): the held-runs index. The Git panel and the Worktrees sheet read the held copies
/// every few seconds; they read only the runs the index lists — and every run whenever the index
/// can't be trusted, so a held copy never reads as lost because the index was stale or missing.
final class HeldRunIndexTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var lock: SchedulerLockHandle!
  private var store: PlaybookRunStore!
  private let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "security")
  private let other = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "docs")
  private var clock = 1_790_000_000.0

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    store = PlaybookRunStore(folder: folder, timeZone: TimeZone(identifier: "UTC")!)
    // As the launch sweep does before anything else writes.
    XCTAssertTrue(try store.rebuildHeldRunIndex(holding: lock))
  }

  override func tearDownWithError() throws {
    lock?.release()
    scratch?.remove()
  }

  // MARK: Helpers

  private func nextDate() -> Date {
    clock += 1
    return Date(timeIntervalSince1970: clock)
  }

  private func worktree(_ key: PlaybookKey) -> CreatedWorktree {
    let path = key.repository + ".worktrees/playbook-" + key.id
    return CreatedWorktree(
      path: path, branch: "cos/playbook-\(key.id)", baseCommit: String(repeating: "a", count: 40), baseBranch: "main",
      launchDirectory: path, repositoryToplevel: key.repository)
  }

  private func record(_ key: PlaybookKey, runID: String, status: PlaybookCopyStatus?, finished: Bool = true)
    -> PlaybookRunRecord
  {
    let started = nextDate()
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .scheduled, slot: started,
      startedAt: started)
    record.copy = status.map { PlaybookRunCopy(ownerID: UUID(), worktree: worktree(key), status: $0) }
    guard finished else { return record }
    // A stop by Chase: quiet, so read at once (an unread run stays in the index's unread list).
    return record.finished(PlaybookRunOutcome(.stopped), at: started, pausedItself: false)
  }

  /// A run made and saved the way CommandOS does it: under the lock, through the store.
  @discardableResult
  private func savedRun(_ key: PlaybookKey, status: PlaybookCopyStatus?, finished: Bool = true) throws
    -> PlaybookRunRecord
  {
    let runID = try store.makeRun(for: key, startedAt: nextDate(), holding: lock)
    let saved = record(key, runID: runID, status: status, finished: finished)
    try store.save(saved, holding: lock)
    return saved
  }

  /// What a CommandOS that doesn't keep the index (an older build) leaves: a run folder and its
  /// record, written straight to disk.
  private func writtenWithoutTheIndex(_ key: PlaybookKey, status: PlaybookCopyStatus?) throws -> PlaybookRunRecord {
    let runID = PlaybookRunStore.stamp(nextDate(), timeZone: TimeZone(identifier: "UTC")!) + "-zz00"
    let run = try store.runFolder(for: key, runID: runID)
    try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
    let written = record(key, runID: runID, status: status)
    try PlaybookJSON.encoder().encode(written).write(to: run.appendingPathComponent("run.json"))
    return written
  }

  /// A finished record replaced in place by a hand (or a disk): the run folder's own times change,
  /// its `runs` folder's don't.
  private func damage(_ record: PlaybookRunRecord) throws {
    let file = try store.runFolder(for: record.playbook, runID: record.runID).appendingPathComponent("run.json")
    try Data("{".utf8).write(to: file)
  }

  private func heldOwners() throws -> Set<UUID> {
    let held = try PlaybookHeldCopies.read(from: store, state: PlaybookStateStore(folder: folder).read())
    return Set(held.map(\.copy.ownerID))
  }

  private func owner(_ record: PlaybookRunRecord) throws -> UUID { try XCTUnwrap(record.copy?.ownerID) }

  private func indexEntries() -> [String]? { HeldRunIndex.read(folder.heldRunsFile).index?.runs }

  private func entry(_ record: PlaybookRunRecord) -> String {
    HeldRunIndex.entry(for: record.playbook, runID: record.runID)
  }

  // MARK: Reads only what may hold a copy

  /// ⟲ The hot path reads only the runs the index lists: finished runs that hold no copy are never
  /// read again (here they are damaged, which a read would throw for), and the kept copy lists.
  func testHeldCopiesReadOnlyTheRunsTheIndexLists() throws {
    let removed = try savedRun(key, status: .removed)
    let skipped = try savedRun(key, status: nil)
    let kept = try savedRun(key, status: .kept(reason: "Fence breach: x"))
    try damage(removed)
    try damage(skipped)

    XCTAssertEqual(try heldOwners(), [try owner(kept)])
    XCTAssertEqual(indexEntries(), [entry(kept)])
  }

  /// A run is listed from the moment its folder is made (before any record), and leaves only when a
  /// save records it finished with no copy held.
  func testARunIsListedFromItsFolderUntilItEndsHoldingNothing() throws {
    let runID = try store.makeRun(for: key, startedAt: nextDate(), holding: lock)
    let made = HeldRunIndex.entry(for: key, runID: runID)
    XCTAssertEqual(indexEntries(), [made])

    try store.save(record(key, runID: runID, status: .inUse, finished: false), holding: lock)
    XCTAssertEqual(indexEntries(), [made])
    try store.save(record(key, runID: runID, status: .kept(reason: "Copy kept: removal failed.")), holding: lock)
    XCTAssertEqual(indexEntries(), [made])
    XCTAssertEqual(try store.markCopyRemoved(at: worktree(key).path, holding: lock), 1)
    XCTAssertEqual(indexEntries(), [])
  }

  // MARK: Crash order

  /// ⟲ A released copy leaves the index only after its record says so: when the record's write
  /// fails (a crash at that moment), the kept copy still lists.
  func testAKeptCopyWhoseReleaseFailedToSaveStillLists() throws {
    let kept = try savedRun(key, status: .kept(reason: "Fence breach: x"))
    let run = try store.runFolder(for: key, runID: kept.runID)
    chmod(run.path, 0o500)
    defer { chmod(run.path, 0o700) }

    XCTAssertThrowsError(try store.markCopyRemoved(at: worktree(key).path, holding: lock))

    XCTAssertEqual(indexEntries(), [entry(kept)])
    XCTAssertEqual(try heldOwners(), [try owner(kept)])
  }

  /// ⟲ A record that may name a held copy is in the index before it is on disk: when the record's
  /// write fails, the index already lists it.
  func testARecordThatMayHoldACopyIsListedBeforeItIsWritten() throws {
    let skipped = try savedRun(key, status: nil)
    XCTAssertEqual(indexEntries(), [])
    let run = try store.runFolder(for: key, runID: skipped.runID)
    chmod(run.path, 0o500)
    defer { chmod(run.path, 0o700) }

    XCTAssertThrowsError(
      try store.save(record(key, runID: skipped.runID, status: .kept(reason: "Fence breach: x")), holding: lock))

    XCTAssertEqual(indexEntries(), [entry(skipped)])
  }

  // MARK: Never trusted when it may be stale

  /// ⟲ A run folder made by a CommandOS that doesn't keep the index (an older build) changes its
  /// `runs` folder's times: readers — this CommandOS or a second one with no lock — read every run,
  /// and its kept copy lists.
  func testARunFolderMadeWithoutTheIndexMakesReadersReadEveryRun() throws {
    try savedRun(key, status: .removed)
    let kept = try writtenWithoutTheIndex(key, status: .kept(reason: "Fence breach: x"))

    let secondCommandOS = PlaybookRunStore(folder: folder)
    XCTAssertEqual(secondCommandOS.runsThatMayHoldCopies().records.map(\.runID).contains(kept.runID), true)
    XCTAssertEqual(try heldOwners(), [try owner(kept)])
  }

  /// ⟲ A playbook's first `runs` folder made without the index is a folder the index never saw:
  /// readers read every run.
  func testANewRunsFolderMadeWithoutTheIndexMakesReadersReadEveryRun() throws {
    try savedRun(key, status: .removed)
    let kept = try writtenWithoutTheIndex(other, status: .kept(reason: "Fence breach: x"))

    XCTAssertEqual(try heldOwners(), [try owner(kept)])
  }

  /// ⟲ An index that is missing, damaged, from another version, or names something that is not a run
  /// is not trusted: readers read every run.
  func testAnUntrustedIndexMakesReadersReadEveryRun() throws {
    let kept = try savedRun(key, status: .kept(reason: "Fence breach: x"))
    let trusted = try XCTUnwrap(HeldRunIndex.read(folder.heldRunsFile).index)
    let encoder = PlaybookJSON.encoder()
    let untrusted: [(String, Data?)] = [
      ("missing", nil),
      ("damaged", Data("{".utf8)),
      ("version 2", try encoder.encode(HeldRunIndex(version: 2, runsFolders: trusted.runsFolders, runs: []))),
      ("not a run", try encoder.encode(HeldRunIndex(version: 1, runsFolders: trusted.runsFolders, runs: ["../x/y"]))),
    ]
    for (name, data) in untrusted {
      unlink(folder.heldRunsFile.path)
      if let data { try data.write(to: folder.heldRunsFile) }
      XCTAssertEqual(try heldOwners(), [try owner(kept)], name)
    }
  }

  // MARK: A folder that can't be listed (review MED-1)

  /// ⟲ A walk that can't list a `runs` folder (it is there, but no permission, too many open files)
  /// never reads it as empty: the rebuild writes no index, the held copies throw (the sheet then
  /// owns nothing) instead of leaving its kept copy out, and once it lists again the copy is back.
  func testARunsFolderThatCantBeListedIsNeverReadAsEmpty() async throws {
    let kept = try savedRun(key, status: .kept(reason: "Fence breach: x"))
    try savedRun(other, status: .removed)
    let runs = folder.runsFolder(for: key)
    chmod(runs.path, 0o300)  // stat works, listing doesn't
    defer { chmod(runs.path, 0o700) }

    XCTAssertNil(HeldRunIndex(runsFolders: store.runsFolderStamps(), walk: store.allRuns()))
    _ = await LaunchSweep.sweep(holding: lock, copies: FakeCopies(), socketDirectory: scratch.url("socks").path)
    XCTAssertNil(store.trustedHeldRunIndex(), "a rebuild that couldn't list a runs folder was trusted")
    XCTAssertThrowsError(try heldOwners(), "a runs folder that can't be listed read as empty")
    _ = try store.makeRun(for: other, startedAt: nextDate(), holding: lock)
    XCTAssertNil(store.trustedHeldRunIndex(), "makeRun trusted a rebuild that couldn't list a runs folder")

    chmod(runs.path, 0o700)
    XCTAssertEqual(try heldOwners(), [try owner(kept)])
  }

  /// ⟲ A project folder that can't be listed hides every runs folder in it: nothing is trusted, and the
  /// held copies throw.
  func testAProjectFolderThatCantBeListedIsNeverReadAsEmpty() throws {
    try savedRun(key, status: .kept(reason: "Fence breach: x"))
    let project = folder.playbookFolder(for: key).deletingLastPathComponent()
    chmod(project.path, 0o300)
    defer { chmod(project.path, 0o700) }

    XCTAssertNil(store.runsFolderStamps())
    XCTAssertNil(store.trustedHeldRunIndex())
    XCTAssertThrowsError(try heldOwners())
  }

  /// ⟲ A record that may hold a copy, saved while the index can't be read right now: the index is
  /// removed rather than left without it, so no reader later trusts an index that misses it.
  func testAnIndexThatCantBeReadAtAnAddIsRemoved() throws {
    let skipped = try savedRun(key, status: nil)
    XCTAssertEqual(indexEntries(), [])
    chmod(folder.heldRunsFile.path, 0o000)

    try store.save(record(key, runID: skipped.runID, status: .kept(reason: "Fence breach: x")), holding: lock)

    chmod(folder.heldRunsFile.path, 0o600)
    XCTAssertEqual(HeldRunIndex.read(folder.heldRunsFile), .missing)
    XCTAssertEqual(try heldOwners().count, 1)
  }

  // MARK: Rebuilt

  /// Waits (at most 5 s) for a background rebuild to make the index trusted.
  private func trustedSoon() async throws -> HeldRunIndex? {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if let index = store.trustedHeldRunIndex() { return index }
      try await Task.sleep(for: .milliseconds(20))
    }
    return nil
  }

  /// ⟲ `makeRun` never walks every run under the write lock (review LOW-1): with an index it can't
  /// trust it starts one rebuild in the background, and the next reader trusts a complete index. The
  /// new run, which has no record yet, is listed again at its first save.
  func testMakeRunRebuildsAnUntrustedIndexInTheBackground() async throws {
    try savedRun(key, status: .removed)
    let kept = try writtenWithoutTheIndex(key, status: .kept(reason: "Fence breach: x"))
    let made = try store.makeRun(for: other, startedAt: nextDate(), holding: lock)

    let rebuilt = try await trustedSoon()
    XCTAssertEqual(rebuilt?.runs, [entry(kept)])
    try store.save(record(other, runID: made, status: nil, finished: false), holding: lock)
    XCTAssertEqual(Set(indexEntries() ?? []), [entry(kept), HeldRunIndex.entry(for: other, runID: made)])
  }

  /// ⟲ The lock holder's read of an untrusted index starts one rebuild in the background; readers walk
  /// every run until it lands. A second CommandOS (no lock) never writes.
  func testTheLockHoldersReadRebuildsAnUntrustedIndexInTheBackground() async throws {
    let kept = try writtenWithoutTheIndex(key, status: .kept(reason: "Fence breach: x"))

    XCTAssertEqual(
      PlaybookRunStore(folder: folder).runsThatMayHoldCopies().records.map(\.runID), [kept.runID])
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertNil(store.trustedHeldRunIndex(), "a reader with no lock rebuilt the index")

    _ = store.runsThatMayHoldCopies(rebuildingWith: lock)
    let rebuilt = try await trustedSoon()
    XCTAssertEqual(rebuilt?.runs, [entry(kept)])
  }

  /// ⟲ The rebuild walks with the write lock free, so a writer never waits on it; and a write that
  /// lands during the walk (which the walk may have missed) makes it discard the walk instead of
  /// writing an index without it.
  func testARebuildWalksWithTheLockFreeAndDiscardsAWalkAWriteLandedDuring() throws {
    let runID = try store.makeRun(for: key, startedAt: nextDate(), holding: lock)
    try FileManager.default.removeItem(at: folder.heldRunsFile)
    let writer = DispatchSemaphore(value: 0)
    let (store, lock) = (try XCTUnwrap(self.store), try XCTUnwrap(self.lock))
    let firstSave = record(key, runID: runID, status: nil, finished: false)

    let wrote = try store.rebuildHeldRunIndex(holding: lock) {
      // A run's first save while the rebuild walks: on another thread, as a run's steps would.
      Thread.detachNewThread {
        try? store.save(firstSave, holding: lock)
        writer.signal()
      }
      XCTAssertEqual(writer.wait(timeout: .now() + 5), .success, "a writer waited on the rebuild's walk")
    }

    XCTAssertFalse(wrote)
    XCTAssertNil(store.trustedHeldRunIndex())
    XCTAssertTrue(try store.rebuildHeldRunIndex(holding: lock))
    XCTAssertEqual(indexEntries(), [HeldRunIndex.entry(for: key, runID: runID)])
  }

  /// ⟲ The launch sweep rebuilds the index from every run: a record edited in place (which no
  /// folder time shows) lists after the next launch.
  func testTheLaunchSweepRebuildsTheIndexFromEveryRun() async throws {
    let finished = try savedRun(key, status: .removed)
    var edited = finished
    edited.copy = PlaybookRunCopy(ownerID: UUID(), worktree: worktree(key), status: .kept(reason: "Fence breach: x"))
    let file = try store.runFolder(for: key, runID: finished.runID).appendingPathComponent("run.json")
    try PlaybookJSON.encoder().encode(edited).write(to: file)

    _ = await LaunchSweep.sweep(holding: lock, copies: FakeCopies())

    XCTAssertEqual(indexEntries(), [entry(finished)])
    XCTAssertEqual(try heldOwners(), [try owner(edited)])
  }

  /// A record that can't be read may name a kept copy: a rebuild lists it, so the hot path keeps
  /// throwing for it (the sheet then owns nothing) until it reads again.
  func testARebuildListsARecordThatCantBeRead() async throws {
    let finished = try savedRun(key, status: .removed)
    try damage(finished)

    _ = await LaunchSweep.sweep(holding: lock, copies: FakeCopies())

    XCTAssertEqual(indexEntries(), [entry(finished)])
    XCTAssertThrowsError(try heldOwners())
  }
}

/// Review LOW-5: what the Playbooks window lists each tick reads each playbook's newest run and the
/// runs that matter now (in flight, holding a copy, unread) — not every run ever.
final class LibraryRunsTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var lock: SchedulerLockHandle!
  private var store: PlaybookRunStore!
  private let one = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "security")
  private let two = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "docs")
  private var clock = 1_790_000_000.0

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
    store = PlaybookRunStore(folder: folder, timeZone: TimeZone(identifier: "UTC")!)
    XCTAssertTrue(try store.rebuildHeldRunIndex(holding: lock))
  }

  override func tearDownWithError() throws {
    lock?.release()
    scratch?.remove()
  }

  @discardableResult
  private func run(_ key: PlaybookKey, unread: Bool = false, kept: Bool = false) throws -> PlaybookRunRecord {
    clock += 60
    let started = Date(timeIntervalSince1970: clock)
    let runID = try store.makeRun(for: key, startedAt: started, holding: lock)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .scheduled, slot: started,
      startedAt: started)
    if kept {
      let path = key.repository + ".worktrees/playbook-" + key.id
      record.copy = PlaybookRunCopy(
        ownerID: UUID(),
        worktree: CreatedWorktree(
          path: path, branch: "cos/playbook-\(key.id)", baseCommit: "a", baseBranch: "main", launchDirectory: path,
          repositoryToplevel: key.repository),
        status: .kept(reason: "Fence breach: x"))
    }
    record = record.finished(PlaybookRunOutcome(unread ? .timedOut : .stopped), at: started, pausedItself: false)
    XCTAssertEqual(record.isUnread, unread)
    try store.save(record, holding: lock)
    return record
  }

  private func counted<T>(_ body: () throws -> T) rethrows -> (T, Int) {
    let counter = RecordReadCounter()
    let value = try PlaybookRunStore.$recordReads.withValue(counter) { try body() }
    return (value, counter.count)
  }

  /// ⟲ 40 runs, yet the list reads 4 records: each playbook's newest, the unread one and the one that
  /// kept its copy — and lists what every run would (the newest first, the unread one, the kept one).
  func testTheLibraryReadsOnlyEachPlaybooksNewestRunAndTheRunsThatMatter() throws {
    let unread = try run(one, unread: true)
    let kept = try run(one, kept: true)
    for _ in 0..<30 { try run(one) }
    for _ in 0..<7 { try run(two) }
    let newestOne = try run(one)

    let (runs, reads) = counted { store.libraryRuns(of: [one, two]) }

    XCTAssertEqual(reads, 4)
    XCTAssertEqual(runs[one]?.first, newestOne)
    XCTAssertEqual(runs[one]?.first, store.runs(of: one).records.first)
    XCTAssertEqual(runs[two]?.first, store.runs(of: two).records.first)
    XCTAssertEqual(Set(runs[one]?.map(\.runID) ?? []), [newestOne.runID, unread.runID, kept.runID])
  }

  /// ⟲ Unread runs pile up when nobody opens their reports: the held copies (read every few seconds)
  /// never read them, only the runs that may hold a copy.
  func testHeldCopiesNeverReadTheUnreadRuns() throws {
    for _ in 0..<10 { try run(one, unread: true) }
    let kept = try run(two, kept: true)

    let (held, reads) = try counted {
      try PlaybookHeldCopies.read(from: store, state: PlaybookStateStore(folder: folder).read())
    }

    XCTAssertEqual(held.map(\.record.runID), [kept.runID])
    XCTAssertEqual(reads, 1)
  }

  /// ⟲ An unread run is listed until its report is shown; then no run reads as unread.
  func testAnUnreadRunIsListedUntilItIsRead() throws {
    let unread = try run(one, unread: true)
    try run(one)
    XCTAssertTrue(store.libraryRuns(of: [one])[one]?.contains { $0.runID == unread.runID } == true)

    XCTAssertTrue(try store.markRead(one, runID: unread.runID, holding: lock))

    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.filter(\.isUnread), [])
  }

  /// ⟲ Reading the newest unread run keeps the dot for an older unread one: its save finds it in that
  /// playbook's runs.
  func testReadingTheNewestUnreadRunKeepsTheDotForAnOlderOne() throws {
    let older = try run(one, unread: true)
    let newer = try run(one, unread: true)
    try run(one)

    XCTAssertTrue(try store.markRead(one, runID: newer.runID, holding: lock))
    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.filter(\.isUnread).map(\.runID), [older.runID])

    XCTAssertTrue(try store.markRead(one, runID: older.runID, holding: lock))
    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.filter(\.isUnread), [])
  }

  /// ⟲ Review MED-2: reading the newest unread run never walks its playbook inside the save (under the
  /// write lock, and on the main actor when a report is shown): the save reads only that record.
  func testReadingTheNewestUnreadRunNeverWalksItsPlaybookInTheSave() throws {
    let older = try run(one, unread: true)
    let newer = try run(one, unread: true)
    for _ in 0..<20 { try run(one) }

    let (_, reads) = try counted { try store.markRead(one, runID: newer.runID, holding: lock) }

    XCTAssertEqual(reads, 1, "the save walked the playbook's runs")
    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.filter(\.isUnread).map(\.runID), [older.runID])
  }

  /// ⟲ A stale unread note is noted again in the background (the list walks that playbook until then):
  /// the save starts it, and the scheduler's list read starts it again if it didn't land.
  func testAStaleUnreadNoteIsNotedAgainInTheBackground() async throws {
    let older = try run(one, unread: true)
    let newer = try run(one, unread: true)
    try run(one)

    XCTAssertTrue(try store.markRead(one, runID: newer.runID, holding: lock))
    _ = store.libraryRuns(of: [one], rebuildingWith: lock)

    let deadline = Date().addingTimeInterval(5)
    while store.trustedHeldRunIndex()?.unread[PlaybookRunStore.runsFolderKey(for: one)]?.runID != older.runID,
      Date() < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(store.trustedHeldRunIndex()?.unread[PlaybookRunStore.runsFolderKey(for: one)]?.runID, older.runID)
    let (runs, reads) = counted { store.libraryRuns(of: [one]) }
    XCTAssertEqual(runs[one]?.filter(\.isUnread).map(\.runID), [older.runID])
    XCTAssertEqual(reads, 2, "the list walked the playbook though its notes are fresh")
  }

  /// ⟲ Review LOW: a folder where the index belongs can never be read as one, so no reader trusts it;
  /// a save goes on (it doesn't fail trying to remove it), and the held copies walk every run.
  func testAFolderWhereTheIndexBelongsNeverFailsASave() throws {
    try FileManager.default.removeItem(at: folder.heldRunsFile)
    try FileManager.default.createDirectory(at: folder.heldRunsFile, withIntermediateDirectories: false)

    let kept = try run(one, kept: true)

    XCTAssertNil(store.trustedHeldRunIndex())
    let held = try PlaybookHeldCopies.read(from: store, state: PlaybookStateStore(folder: folder).read())
    XCTAssertEqual(held.map(\.record.runID), [kept.runID])
  }

  /// ⟲ A noted newest unread run whose record no longer says so (it was read, and a crash came before
  /// the index heard): the list walks that playbook, so an older unread run still shows.
  func testANotedUnreadRunThatNoLongerSaysSoMakesTheListWalkThatPlaybook() throws {
    let older = try run(one, unread: true)
    var newer = try run(one, unread: true)
    newer.isUnread = false
    try PlaybookJSON.encoder().encode(newer).write(
      to: try store.runFolder(for: one, runID: newer.runID).appendingPathComponent("run.json"))

    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.filter(\.isUnread).map(\.runID), [older.runID])
  }

  /// ⟲ A newest run whose record can't be read (a crash before it was written, a damaged file): that
  /// playbook's runs are walked, so its newest readable run still shows.
  func testANewestRunWithNoReadableRecordMakesTheListWalkThatPlaybook() throws {
    let older = try run(one)
    let newest = try run(one)
    try FileManager.default.removeItem(
      at: try store.runFolder(for: one, runID: newest.runID).appendingPathComponent("run.json"))

    XCTAssertEqual(store.libraryRuns(of: [one])[one]?.first, older)
  }

  /// ⟲ An index rebuilt from every run knows each playbook's newest run, and an untrusted one lists
  /// every run.
  func testTheNewestRunSurvivesARebuildAndAnUntrustedIndexListsEveryRun() throws {
    for _ in 0..<5 { try run(one) }
    let newest = try run(one)
    unlink(folder.heldRunsFile.path)
    let (untrusted, everyRead) = counted { store.libraryRuns(of: [one]) }
    XCTAssertEqual(untrusted[one]?.count, 6)
    XCTAssertEqual(everyRead, 6)

    XCTAssertTrue(try store.rebuildHeldRunIndex(holding: lock))
    let (rebuilt, reads) = counted { store.libraryRuns(of: [one]) }
    XCTAssertEqual(rebuilt[one], [newest])
    XCTAssertEqual(reads, 1)
  }
}
