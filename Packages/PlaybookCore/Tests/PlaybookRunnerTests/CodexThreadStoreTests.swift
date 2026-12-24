import Foundation
import SQLite3
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PP8 #5 (PB0 V8): a Codex audit is `--ephemeral`, so it writes no `state_5.threads` row. A row
/// whose `cwd` is the copy, after the run and not before, is a breach. The store is read from a
/// private copy; Codex's own files are never opened.
final class CodexThreadStoreTests: XCTestCase {
  private var scratch: URL!
  private var codexHome: URL!
  private var writer: OpaquePointer?

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-store-\(UUID().uuidString.prefix(8))", isDirectory: true)
    codexHome = scratch.appendingPathComponent("codex-home", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let writer { sqlite3_close(writer) }
    try? FileManager.default.removeItem(at: scratch)
  }

  private var database: URL { codexHome.appendingPathComponent(CodexThreadStore.fileName) }

  private var copy: CreatedWorktree {
    let path = scratch.appendingPathComponent("repo.worktrees/playbook-audit").path
    return CreatedWorktree(
      path: path, branch: "cos/playbook-audit", baseCommit: "abc", baseBranch: "main",
      launchDirectory: path + "/app", repositoryToplevel: scratch.appendingPathComponent("repo").path)
  }

  /// A Codex-like store in WAL mode. The writer stays open, so what it inserts stays in the -wal
  /// file (no checkpoint): the check must read the WAL too.
  private func makeStore() throws {
    XCTAssertEqual(sqlite3_open(database.path, &writer), SQLITE_OK)
    try execute("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
    try execute("CREATE TABLE threads (id TEXT PRIMARY KEY, cwd TEXT NOT NULL, created_at INTEGER NOT NULL, title TEXT);")
    try execute("INSERT INTO threads VALUES ('t-repo', '\(scratch.appendingPathComponent("repo").path)', 1, NULL);")
  }

  /// Codex quits: its last connection checkpoints the WAL and removes the `-wal` and `-shm`. The store
  /// stays in WAL mode (header bytes 18 and 19 are 2), with no `-wal` beside it. macOS's SQLite keeps
  /// both files on close (Codex's own SQLite does not), so the emptied pair is removed here.
  private func closeStore() throws {
    try execute("PRAGMA wal_checkpoint(TRUNCATE);")
    XCTAssertEqual(sqlite3_close(writer), SQLITE_OK)
    writer = nil
    let wal = database.path + "-wal"
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: wal)[.size] as? Int, 0, "the -wal holds no frame")
    for suffix in ["-wal", "-shm"] { try FileManager.default.removeItem(atPath: database.path + suffix) }
    let header = try FileHandle(forReadingFrom: database).read(upToCount: 20) ?? Data()
    XCTAssertEqual(Array(header.suffix(2)), [2, 2], "the store is still in WAL mode")
    XCTAssertEqual(walFiles(), [], "no Codex process holds the store, so it has no -wal or -shm")
  }

  private func reopenStore() {
    XCTAssertEqual(sqlite3_open(database.path, &writer), SQLITE_OK)
  }

  /// The store's `-wal` and `-shm` in Codex's folder, by suffix.
  private func walFiles() -> [String] {
    ["-wal", "-shm"].filter { FileManager.default.fileExists(atPath: database.path + $0) }
  }

  private func insertThread(cwd: String, id: String = "t-\(UUID().uuidString.prefix(6))") throws {
    try execute("INSERT INTO threads VALUES ('\(id)', '\(cwd)', 2, 'audit');")
  }

  private func execute(_ sql: String) throws {
    var error: UnsafeMutablePointer<CChar>?
    let status = sqlite3_exec(writer, sql, nil, nil, &error)
    defer { sqlite3_free(error) }
    guard status == SQLITE_OK else { throw NSError(domain: error.map { String(cString: $0) } ?? "sqlite", code: Int(status)) }
  }

  private func snapshot() -> MemorySnapshot {
    AuditMemoryChecks.check(for: .codex).memorySnapshot(configHome: codexHome.path, copy: copy)
  }

  /// ⟲ A thread row for the copy's launch folder, written during the run, is a breach — read from
  /// the uncheckpointed WAL.
  func testARowForTheCopyIsABreach() throws {
    try makeStore()
    let before = snapshot()

    try insertThread(cwd: copy.launchDirectory)

    XCTAssertEqual(
      AuditMemoryStores.problems(before: before, after: snapshot()),
      ["The audit left a Codex thread record for its copy (state_5.sqlite)."])
  }

  /// ⟲ The copy's root counts as much as its launch folder, by either spelling.
  func testARowForTheCopysRootIsABreachToo() throws {
    try makeStore()
    let before = snapshot()

    try insertThread(cwd: copy.path)

    XCTAssertEqual(AuditMemoryStores.problems(before: before, after: snapshot()).count, 1)
  }

  /// Chase's own Codex sessions write rows for other folders all day: no breach.
  func testRowsForOtherFoldersAreNoBreach() throws {
    try makeStore()
    let before = snapshot()

    try insertThread(cwd: scratch.appendingPathComponent("repo").path)
    try insertThread(cwd: copy.path + "-other")

    XCTAssertEqual(AuditMemoryStores.problems(before: before, after: snapshot()), [])
  }

  /// A row already there before the run (an earlier run of the same playbook) is not this run's.
  func testARowFromBeforeTheRunIsNotThisRunsBreach() throws {
    try makeStore()
    try insertThread(cwd: copy.launchDirectory, id: "t-earlier")
    let before = snapshot()

    XCTAssertEqual(AuditMemoryStores.problems(before: before, after: snapshot()), [])
  }

  /// ⟲ Fail closed: a store that exists but cannot be read (not SQLite, or no `threads` table) is a
  /// problem after the run, never a silent pass.
  func testAStoreThatCannotBeReadIsAProblem() throws {
    try Data("not a database".utf8).write(to: database)
    let unreadable = snapshot()
    let problems = AuditMemoryStores.problems(before: unreadable, after: unreadable)
    XCTAssertEqual(problems.count, 1)
    XCTAssertTrue(problems[0].hasPrefix("Codex's thread store could not be checked (state_5.sqlite)"), problems[0])

    try FileManager.default.removeItem(at: database)
    try makeStore()
    try execute("DROP TABLE threads;")
    XCTAssertEqual(AuditMemoryStores.problems(before: snapshot(), after: snapshot()).count, 1)
  }

  /// No store at all is no row; one Codex makes during the run with no row for the copy is no breach.
  func testNoStoreIsNoRow() throws {
    let before = snapshot()
    XCTAssertEqual(before.stores.map(\.entries), [[]])
    try makeStore()
    XCTAssertEqual(AuditMemoryStores.problems(before: before, after: snapshot()), [])
  }

  /// A store that could not be read before the run is no baseline: a row for the copy after it is a
  /// breach; none is fine.
  func testAnUnreadableBaselineComparesWithNoRows() throws {
    try Data("not a database".utf8).write(to: database)
    let unreadable = snapshot()
    try FileManager.default.removeItem(at: database)
    try makeStore()
    XCTAssertEqual(AuditMemoryStores.problems(before: unreadable, after: snapshot()), [])
    try insertThread(cwd: copy.launchDirectory)
    XCTAssertEqual(AuditMemoryStores.problems(before: unreadable, after: snapshot()).count, 1)
  }

  /// The check leaves Codex's folder as it was (names, sizes, times) and its scratch copy is gone.
  func testCodexsFolderIsLeftAsItWas() throws {
    try makeStore()
    try insertThread(cwd: copy.launchDirectory)
    let listing = { () throws -> [String] in
      try FileManager.default.contentsOfDirectory(atPath: self.codexHome.path).sorted().map { name in
        let attributes = try FileManager.default.attributesOfItem(atPath: self.codexHome.appendingPathComponent(name).path)
        return "\(name) \(attributes[.size] ?? "") \(attributes[.modificationDate] ?? "")"
      }
    }
    let before = try listing()
    let leftovers = { () -> [String] in
      ((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? [])
        .filter { $0.hasPrefix(CodexThreadStore.scratchPrefix) }
    }
    let scratchBefore = leftovers()

    _ = snapshot()

    XCTAssertEqual(try listing(), before)
    XCTAssertEqual(leftovers(), scratchBefore, "the store's copy was left behind")
  }

  // MARK: - Both WAL states (PP9 defect 1)

  /// ⟲ PP9 defect 1: when no Codex process holds the store, it has no `-wal`. Its copy is read — no
  /// row before the run is no read problem — and a row for the copy, checkpointed into the store
  /// itself, is still a breach.
  func testAStoreWithNoWALIsRead() throws {
    try makeStore()
    try closeStore()
    let before = snapshot()
    XCTAssertEqual(before.stores.map(\.readProblem), [nil])
    XCTAssertEqual(before.stores.map(\.entries), [[]])

    reopenStore()
    try insertThread(cwd: copy.launchDirectory)
    try closeStore()

    XCTAssertEqual(
      AuditMemoryStores.problems(before: before, after: snapshot()),
      ["The audit left a Codex thread record for its copy (state_5.sqlite)."])
  }

  /// ⟲ The same row is found in each state Codex leaves its store in: held open with its row only
  /// in the `-wal` (and a `-shm` beside it), checkpointed with an empty `-wal`, and closed with none.
  func testARowForTheCopyIsFoundInEveryWALState() throws {
    try makeStore()
    let before = snapshot()
    try insertThread(cwd: copy.launchDirectory, id: "t-audit")
    let row = try XCTUnwrap(snapshot().stores.first?.entries?.first)
    XCTAssertTrue(row.hasPrefix("id=t-audit\u{0}"), row)

    XCTAssertEqual(walFiles(), ["-wal", "-shm"])
    XCTAssertEqual(snapshot().stores.map(\.entries), [[row]], "held open, row in the -wal")
    try execute("PRAGMA wal_checkpoint(TRUNCATE);")
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: database.path + "-wal")[.size] as? Int, 0)
    XCTAssertEqual(snapshot().stores.map(\.entries), [[row]], "held open, empty -wal")
    try closeStore()
    XCTAssertEqual(snapshot().stores.map(\.entries), [[row]], "closed, no -wal")
    XCTAssertEqual(AuditMemoryStores.problems(before: before, after: snapshot()).count, 1)
  }

  /// ⟲ Still fail closed with no `-wal`: a store whose table pages are damaged cannot be checked,
  /// and that is a problem after the run, never a silent pass.
  func testADamagedStoreWithNoWALIsAProblem() throws {
    try makeStore()
    try closeStore()
    let handle = try FileHandle(forUpdating: database)
    let header = try XCTUnwrap(try handle.read(upToCount: 18))
    let pageSize = Int(header[16]) << 8 | Int(header[17])
    try handle.seek(toOffset: UInt64(pageSize))
    try handle.write(contentsOf: Data(repeating: 0xFF, count: pageSize))
    try handle.close()

    let problems = AuditMemoryStores.problems(before: MemorySnapshot(stores: []), after: snapshot())

    XCTAssertEqual(problems.count, 1)
    XCTAssertTrue(problems[0].hasPrefix("Codex's thread store could not be checked (state_5.sqlite): "), problems[0])
  }

  /// ⟲ Reading a store with no `-wal` makes no `-wal` or `-shm` in Codex's folder and changes
  /// nothing there: only the private copy is ever opened.
  func testAStoreWithNoWALIsLeftAsItWas() throws {
    try makeStore()
    try insertThread(cwd: copy.launchDirectory)
    try closeStore()
    let attributes = { () throws -> [String] in
      let info = try FileManager.default.attributesOfItem(atPath: self.database.path)
      return ["\(info[.size] ?? "")", "\(info[.modificationDate] ?? "")"]
    }
    let before = try attributes()

    XCTAssertEqual(snapshot().stores.map { $0.entries?.count }, [1])

    XCTAssertEqual(walFiles(), [])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: codexHome.path), [CodexThreadStore.fileName])
    XCTAssertEqual(try attributes(), before)
  }

  // MARK: - A copy that is a link (review LOW-1)

  /// Copies like `copyItem` would if the store were swapped for a link: each file in `linked` is
  /// copied as a link to Codex's own file.
  private func linkingFiles(_ linked: Set<String>) -> CodexThreadStore.StoreFiles {
    let live = CodexThreadStore.StoreFiles.live
    return CodexThreadStore.StoreFiles(
      state: live.state,
      copy: { from, to in
        guard linked.contains(from.lastPathComponent) else { return try live.copy(from, to) }
        try FileManager.default.createSymbolicLink(at: to, withDestinationURL: from)
      },
      pause: { _ in })
  }

  private func linkedSnapshot(_ linked: Set<String>) -> MemorySnapshot.Store {
    CodexThreadStore.snapshot(
      codexHome: codexHome.path, folders: CodexThreadStore.folders(of: copy), files: linkingFiles(linked))
  }

  /// ⟲ The copy is opened read-write, so it must be a regular file: opened through a link, SQLite
  /// would make a `-wal` and `-shm` beside Codex's own store. A copy that is a link is a read
  /// problem, and Codex's folder is left as it was.
  func testACopyThatIsALinkIsAProblemAndIsNotOpened() throws {
    try makeStore()
    try insertThread(cwd: copy.launchDirectory)
    try closeStore()

    let store = linkedSnapshot([CodexThreadStore.fileName])

    XCTAssertNil(store.entries)
    XCTAssertEqual(
      store.readProblem, "Codex's thread store could not be checked (state_5.sqlite): the store's copy is not a regular file")
    XCTAssertEqual(walFiles(), [], "SQLite wrote beside Codex's store")
  }

  /// ⟲ The same for a copied `-wal`, named before SQLite opens anything. What was seen without the
  /// check (2026-10-02, this test): SQLite itself refused the linked `-wal` ("unable to open database
  /// file"), and Codex's `-wal` kept its bytes. A checkpoint through the link was not seen.
  func testACopiedWALThatIsALinkIsAProblemAndIsNotOpened() throws {
    try makeStore()
    try insertThread(cwd: copy.launchDirectory)
    let wal = database.path + "-wal"
    let before = try Data(contentsOf: URL(fileURLWithPath: wal))
    XCTAssertGreaterThan(before.count, 0)

    let store = linkedSnapshot([CodexThreadStore.fileName + "-wal"])

    XCTAssertNil(store.entries)
    XCTAssertEqual(
      store.readProblem, "Codex's thread store could not be checked (state_5.sqlite): the store's copy is not a regular file")
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: wal)), before, "Codex's -wal changed")
  }

  // MARK: - A copy that tears (review LOW-5)

  /// Each copy and pause, in order; `betweenCopies` runs once, right after the first copy.
  private final class FileLog: @unchecked Sendable {
    let lock = NSLock()
    var copies: [String] = []
    var pauses: [TimeInterval] = []
    var betweenCopies: (() -> Void)?
  }

  private func files(
    _ log: FileLog, state: (@Sendable (String) -> CodexThreadStore.FileState)? = nil
  ) -> CodexThreadStore.StoreFiles {
    let live = CodexThreadStore.StoreFiles.live
    return CodexThreadStore.StoreFiles(
      state: state ?? live.state,
      copy: { from, to in
        try live.copy(from, to)
        let hook = log.lock.withLock { () -> (() -> Void)? in
          log.copies.append(from.lastPathComponent)
          defer { log.betweenCopies = nil }
          return log.betweenCopies
        }
        hook?()
      },
      pause: { seconds in log.lock.withLock { log.pauses.append(seconds) } })
  }

  private func snapshot(_ files: CodexThreadStore.StoreFiles) -> MemorySnapshot {
    MemorySnapshot(stores: [
      CodexThreadStore.snapshot(codexHome: codexHome.path, folders: CodexThreadStore.folders(of: copy), files: files)
    ])
  }

  /// ⟲ The audit's row is written between the WAL's copy and the store's: the copy saw the WAL
  /// change, waits, and is taken again — so the row is not missed. The WAL is copied first.
  func testAWriteBetweenTheTwoCopiesIsNotMissed() throws {
    try makeStore()
    let before = snapshot()
    let log = FileLog()
    log.betweenCopies = { try? self.insertThread(cwd: self.copy.launchDirectory) }

    let after = snapshot(files(log))

    XCTAssertEqual(
      AuditMemoryStores.problems(before: before, after: after),
      ["The audit left a Codex thread record for its copy (state_5.sqlite)."])
    XCTAssertEqual(log.copies, ["state_5.sqlite-wal", "state_5.sqlite", "state_5.sqlite-wal", "state_5.sqlite"])
    XCTAssertEqual(log.pauses, [CodexThreadStore.retryDelay])
  }

  /// ⟲ A store that changes during every copy is taken at most `attempts` times, with a pause
  /// between tries (injected: nothing sleeps), then counts as unreadable — fail closed.
  func testAStoreThatKeepsChangingIsAProblemAfterBoundedTries() throws {
    try makeStore()
    final class Counter: @unchecked Sendable {
      let lock = NSLock()
      var value: Int64 = 0
      func next() -> Int64 { lock.withLock { value += 1; return value } }
    }
    let counter = Counter()
    let log = FileLog()

    let after = snapshot(files(log, state: { _ in .file(inode: 1, size: 1, modified: counter.next()) }))

    let problems = AuditMemoryStores.problems(before: MemorySnapshot(stores: []), after: after)
    XCTAssertEqual(problems, ["Codex's thread store could not be checked (state_5.sqlite): the store changed while it was copied"])
    XCTAssertEqual(log.pauses, Array(repeating: CodexThreadStore.retryDelay, count: CodexThreadStore.attempts - 1))
    XCTAssertLessThanOrEqual(log.pauses.reduce(0, +), 0.5)
  }

  /// The memory check is Codex's own: Claude's adapter still looks only at its copy-keyed folders.
  func testEachAdapterChecksItsOwnStores() {
    XCTAssertEqual(snapshot().stores.map(\.path), [database.path])
    XCTAssertEqual(
      AuditMemoryChecks.check(for: .claude).memorySnapshot(configHome: codexHome.path, copy: copy).stores.map(\.path),
      AuditMemoryStores.auditOnlyStores(configHome: codexHome.path, copy: copy).map(\.path))
  }
}
