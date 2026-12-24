import Darwin
import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PB2b issue 4 (plan §3.1, A15): the run and state stores — layout, 0700, atomic replace, unique run
/// folders, an unreadable state that blocks runs and is never overwritten, move-aside that renames.
final class PlaybookStoreTests: XCTestCase {
  private var scratch: PB2bScratch!
  private var folder: PlaybookDataFolder!
  private var lock: SchedulerLockHandle!
  private let key = PlaybookKey(repository: "/private/tmp/commandos-test/My Repo", projectSubpath: "", id: "security")
  private let utc = TimeZone(identifier: "UTC")!

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
    folder = PlaybookDataFolder(dataFolder: scratch.url("CommandOS"))
    lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: folder))
  }

  override func tearDownWithError() throws {
    lock?.release()
    scratch?.remove()
  }

  private func mode(_ url: URL) -> mode_t {
    var info = stat()
    XCTAssertEqual(lstat(url.path, &info), 0, url.path)
    return info.st_mode & 0o777
  }

  private func record(_ runID: String, startedAt: Date, copy: PlaybookRunCopy? = nil) -> PlaybookRunRecord {
    PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil, startedAt: startedAt
    ).withCopy(copy)
  }

  // MARK: Layout

  func testLayoutNamesTheProjectByFolderAndPathHash() {
    let other = PlaybookKey(repository: "/private/tmp/elsewhere/My Repo", projectSubpath: "", id: "security")
    let projectKey = PlaybookDataFolder.projectKey(for: key)

    XCTAssertTrue(projectKey.hasPrefix("My-Repo-"), projectKey)
    XCTAssertEqual(projectKey.count, "My-Repo-".count + 8)
    XCTAssertNotEqual(projectKey, PlaybookDataFolder.projectKey(for: other))
    XCTAssertEqual(
      folder.runsFolder(for: key).path, scratch.url("CommandOS/playbooks/\(projectKey)/security/runs").path)
    let sub = PlaybookKey(repository: key.repository, projectSubpath: "App/", id: "security")
    XCTAssertTrue(PlaybookDataFolder.projectKey(for: sub).hasPrefix("App-"))
  }

  /// ⟲ Every Playbooks folder is 0700 and every file 0600: reports hold paths and maybe secrets.
  func testFoldersAre0700AndFiles0600() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    let runID = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 0), holding: lock)
    try runs.save(record(runID, startedAt: Date(timeIntervalSince1970: 0)), holding: lock)
    try runs.saveLedger(.empty, for: key, holding: lock)
    try PlaybookStateStore(folder: folder).update(holding: lock) { $0.settingPauseAll(true, now: Date()) }

    let run = try runs.runFolder(for: key, runID: runID)
    for folder in [folder.url, run.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent(),
      run.deletingLastPathComponent().deletingLastPathComponent(), run.deletingLastPathComponent(), run]
    {
      XCTAssertEqual(mode(folder), 0o700, folder.path)
    }
    for file in [run.appendingPathComponent("run.json"), folder.ledgerFile(for: key), folder.stateFile, folder.lockFile] {
      XCTAssertEqual(mode(file), 0o600, file.path)
    }
  }

  /// An older, wider folder is tightened; a link where a Playbooks folder belongs is refused.
  func testWiderFoldersAreTightenedAndLinksRefused() throws {
    let projectFolder = folder.playbookFolder(for: key).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
    chmod(folder.url.path, 0o755)
    try folder.makeFolders(upTo: projectFolder)
    XCTAssertEqual(mode(folder.url), 0o700)

    let elsewhere = scratch.url("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: folder.playbookFolder(for: key), withDestinationURL: elsewhere)
    XCTAssertThrowsError(try folder.makeFolders(upTo: folder.runsFolder(for: key))) { error in
      XCTAssertEqual(error as? PlaybookStoreError, .notAFolder(folder.playbookFolder(for: key).path))
    }
  }

  // MARK: Atomic writes

  /// ⟲ A write that fails after the new bytes are on disk but before the rename leaves the old file
  /// whole, and no temporary file behind.
  func testAFailedWriteLeavesTheOldStateWhole() throws {
    struct Crash: Error {}
    let store = PlaybookStateStore(folder: folder)
    try store.update(holding: lock) { $0.settingPauseAll(true, now: Date()) }
    let before = try Data(contentsOf: folder.stateFile)

    let crashing = PlaybookStateStore(folder: folder, beforeReplacing: { throw Crash() })
    XCTAssertThrowsError(try crashing.update(holding: lock) { $0.settingPauseAll(false, now: Date()) })

    XCTAssertEqual(try Data(contentsOf: folder.stateFile), before)
    XCTAssertEqual(store.read().states?.isPauseAll, true)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasPrefix(".tmp-") }
    XCTAssertEqual(leftovers, [])
  }

  // MARK: Run folders

  /// ⟲ Two runs in the same second get two folders: a taken name draws new characters.
  func testRunFoldersAreUniqueWithinOneSecond() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    let started = Date(timeIntervalSince1970: 1_790_000_000)
    final class Draws: @unchecked Sendable {
      var values = ["aaaa", "aaaa", "bbbb"]
      func next() -> String { values.removeFirst() }
    }
    let draws = Draws()

    let first = try runs.makeRun(for: key, startedAt: started, holding: lock, random: draws.next)
    let second = try runs.makeRun(for: key, startedAt: started, holding: lock, random: draws.next)

    XCTAssertEqual(first, "2026-09-21-141320-aaaa")
    XCTAssertEqual(second, "2026-09-21-141320-bbbb")
    XCTAssertTrue(FileManager.default.fileExists(atPath: try runs.runFolder(for: key, runID: second).path))
  }

  func testRunIDsRefusePathTricks() {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    for bad in ["../x", "2026-09-21-142000-ab/c", "2026-09-21-142000-ABCD", ""] {
      XCTAssertThrowsError(try runs.runFolder(for: key, runID: bad), bad)
    }
  }

  func testRunRecordsListNewestFirstAndTheirChangesNeedTheLock() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    let older = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 100), holding: lock)
    let newer = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 200), holding: lock)
    try runs.save(record(older, startedAt: Date(timeIntervalSince1970: 100)), holding: lock)
    var unread = record(newer, startedAt: Date(timeIntervalSince1970: 200))
    unread.isUnread = true
    try runs.save(unread, holding: lock)

    XCTAssertEqual(runs.runs(of: key).records.map(\.runID), [newer, older])
    XCTAssertEqual(runs.allRuns().records.count, 2)
    XCTAssertTrue(try runs.markRead(key, runID: newer, holding: lock))
    XCTAssertEqual(try runs.record(for: key, runID: newer)?.isUnread, false)

    lock.release()
    XCTAssertThrowsError(try runs.markRead(key, runID: older, holding: lock)) { error in
      XCTAssertEqual(error as? PlaybookStoreError, .lockNotHeld)
    }
  }

  func testAnUnreadableRunRecordIsListedNotDropped() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    let runID = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 100), holding: lock)
    try Data("{".utf8).write(to: try runs.runFolder(for: key, runID: runID).appendingPathComponent("run.json"))

    let listing = runs.allRuns()
    XCTAssertEqual(listing.records, [])
    XCTAssertEqual(listing.unreadable.map(\.folder.lastPathComponent), [runID])
  }

  func testMarkingAKeptCopyRemovedChangesOnlyFinishedRunsThatKeptIt() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    let worktree = CreatedWorktree(
      path: scratch.url("repo.worktrees/playbook-security").path, branch: "cos/playbook-security", baseCommit: "abc",
      baseBranch: "main", launchDirectory: scratch.url("repo.worktrees/playbook-security").path,
      repositoryToplevel: scratch.url("repo").path)
    let kept = PlaybookRunCopy(ownerID: UUID(), worktree: worktree, status: .kept(reason: "Fence breach"))
    let runID = try runs.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 100), holding: lock)
    let finished = record(runID, startedAt: Date(timeIntervalSince1970: 100), copy: kept)
      .finished(PlaybookRunOutcome(.timedOut), at: Date(timeIntervalSince1970: 200), pausedItself: false)
    try runs.save(finished, holding: lock)

    XCTAssertEqual(try runs.markCopyRemoved(at: worktree.path, holding: lock), 1)
    XCTAssertEqual(try runs.record(for: key, runID: runID)?.copy?.status, .removedLater)
    XCTAssertEqual(try runs.markCopyRemoved(at: worktree.path, holding: lock), 0)
  }

  func testALedgerFromANewerCommandOSIsUnreadable() throws {
    let runs = PlaybookRunStore(folder: folder, timeZone: utc)
    XCTAssertEqual(try runs.ledger(for: key), .empty)
    try folder.makeFolders(upTo: folder.playbookFolder(for: key))
    try Data(#"{"version":2,"lastIssuedNumber":0,"findings":[]}"#.utf8).write(to: folder.ledgerFile(for: key))
    XCTAssertThrowsError(try runs.ledger(for: key)) { error in
      guard case .unreadableLedger? = error as? PlaybookStoreError else { return XCTFail("\(error)") }
    }
  }

  // MARK: Unreadable state (A15)

  /// ⟲ An unreadable state.json is never overwritten: the change never runs and the bytes stay.
  func testUnreadableStateIsNeverOverwritten() throws {
    let store = PlaybookStateStore(folder: folder)
    let damaged = Data("{\"schemaVersion\": 1, \"entr".utf8)
    try damaged.write(to: folder.stateFile)

    guard case .unreadable = store.read() else { return XCTFail("damaged state read as readable") }
    XCTAssertThrowsError(try store.update(holding: lock) { $0.settingPauseAll(true, now: Date()) }) { error in
      guard case .unreadableState? = error as? PlaybookStoreError else { return XCTFail("\(error)") }
    }
    XCTAssertEqual(try Data(contentsOf: folder.stateFile), damaged)
  }

  func testStateFromANewerCommandOSIsUnreadable() throws {
    try Data(#"{"schemaVersion":2,"isPauseAll":false,"entries":[]}"#.utf8).write(to: folder.stateFile)
    XCTAssertEqual(
      PlaybookStateStore(folder: folder).read(), .unreadable("it was written by a newer version of Corc (format 2)"))
  }

  /// ⟲ Move aside renames — never deletes, never replaces an earlier moved-aside file — and every
  /// playbook then reads as Off.
  func testMoveAsideRenamesAndNeverReplaces() throws {
    let store = PlaybookStateStore(folder: folder)
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    try Data("first".utf8).write(to: folder.stateFile)
    let firstAside = try store.moveAside(holding: lock, now: now, timeZone: utc)
    try Data("second".utf8).write(to: folder.stateFile)
    let secondAside = try store.moveAside(holding: lock, now: now, timeZone: utc)

    XCTAssertEqual(firstAside.lastPathComponent, "state.json.unreadable-20260921-141320")
    XCTAssertEqual(secondAside.lastPathComponent, "state.json.unreadable-20260921-141320-2")
    XCTAssertEqual(try String(contentsOf: firstAside, encoding: .utf8), "first")
    XCTAssertEqual(try String(contentsOf: secondAside, encoding: .utf8), "second")
    XCTAssertEqual(store.read(), .readable(.empty))
  }

  func testMoveAsideRefusesAReadableState() throws {
    let store = PlaybookStateStore(folder: folder)
    XCTAssertThrowsError(try store.moveAside(holding: lock, now: Date())) { error in
      XCTAssertEqual(error as? PlaybookStoreError, .stateIsReadable)
    }
    try store.update(holding: lock) { $0.settingPauseAll(true, now: Date()) }
    XCTAssertThrowsError(try store.moveAside(holding: lock, now: Date()))
    XCTAssertEqual(store.read().states?.isPauseAll, true)
  }
}
