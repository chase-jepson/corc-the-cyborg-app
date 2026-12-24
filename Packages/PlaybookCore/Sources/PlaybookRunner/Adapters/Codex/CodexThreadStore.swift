import Darwin
import Foundation
import SQLite3
import WorktreeCore

/// Codex's memory check (PP8 #5, PB0 V8). Codex keeps one row per session in
/// `<CODEX_HOME>/state_5.sqlite`, table `threads`, with the session's working folder in `cwd`.
/// `memories_1` and `goals_1` are keyed by thread only, so the path lives in `threads.cwd`. An audit
/// runs `--ephemeral` and writes no row; a row whose `cwd` is the copy, new after the run, is a
/// breach. Rows for other folders are Chase's own sessions and never count.
///
/// Codex's own files are never opened: the store's `-wal`, then the store, are copied to a scratch
/// folder, and only that copy is opened (`query`). Chase's own Codex sessions write the store all
/// day, so a copy can tear (review LOW-5): each file's inode, size and modification time are read
/// before and after the copy, and a copy that saw a change is taken again after `retryDelay`. The
/// WAL goes first: frames the store already holds replay harmlessly, while frames lost to a
/// checkpoint between the two copies would hide a row.
public enum CodexThreadStore {
  public static let fileName = "state_5.sqlite"
  /// More matching rows than this read as "changed" whatever they are.
  static let rowLimit = 5_000
  static let attempts = 5
  static let retryDelay: TimeInterval = 0.1
  static let scratchPrefix = "commandos-codex-state-"

  /// The store's rows whose `cwd` is one of `folders`, as `MemorySnapshot` keeps them: one
  /// fingerprint per row; none when there is no store; nil, with `readProblem`, when it cannot be read.
  public static func snapshot(codexHome: String, folders: [String]) -> MemorySnapshot.Store {
    snapshot(codexHome: codexHome, folders: folders, files: .live)
  }

  static func snapshot(codexHome: String, folders: [String], files: StoreFiles) -> MemorySnapshot.Store {
    let database = URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent(fileName)
    let changed = "The audit left a Codex thread record for its copy (\(fileName))."
    var lastError = ""
    for attempt in 0..<attempts {
      if attempt > 0 { files.pause(retryDelay) }
      switch rows(of: database, folders: folders, files: files) {
      case .success(let rows):
        return MemorySnapshot.Store(path: database.path, entries: rows, changeProblem: changed)
      case .failure(let error):
        lastError = error.message
      }
    }
    return MemorySnapshot.Store(
      path: database.path, entries: nil, changeProblem: changed,
      readProblem: "Codex's thread store could not be checked (\(fileName)): \(lastError)",
      subject: "Codex's own history file")
  }

  /// The folders a row for this copy could name: its root and launch folder, as given and as
  /// `realpath` spells them.
  static func folders(
    of copy: CreatedWorktree, realPath: (String) -> String? = AuditCommandBuilder.realPath
  ) -> [String] {
    let given = [copy.path, copy.launchDirectory]
    var seen = Set<String>()
    return (given + given.compactMap(realPath)).filter { seen.insert($0).inserted }
  }

  struct ReadError: Error {
    let message: String
    static let changedWhileCopied = ReadError(message: "the store changed while it was copied")
    static let notARegularFile = ReadError(message: "the store's copy is not a regular file")
  }

  /// A file as the copy depends on it.
  enum FileState: Equatable, Sendable {
    case absent
    /// A regular file: its inode, size and modification time (nanoseconds).
    case file(inode: UInt64, size: Int64, modified: Int64)
    case unusable(String)
  }

  /// The file work a snapshot does; tests hand in their own.
  struct StoreFiles: Sendable {
    var state: @Sendable (String) -> FileState
    var copy: @Sendable (URL, URL) throws -> Void
    var pause: @Sendable (TimeInterval) -> Void

    static let live = StoreFiles(
      state: { path in
        var info = stat()
        guard lstat(path, &info) == 0 else {
          return errno == ENOENT ? .absent : .unusable(String(cString: strerror(errno)))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return .unusable("not a regular file") }
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return .file(inode: UInt64(info.st_ino), size: Int64(info.st_size), modified: modified)
      },
      copy: { try FileManager.default.copyItem(at: $0, to: $1) },
      pause: { Thread.sleep(forTimeInterval: $0) })
  }

  /// Sorted row fingerprints; `[]` when the store is not there.
  static func rows(of database: URL, folders: [String], files: StoreFiles) -> Result<[String], ReadError> {
    let wal = URL(fileURLWithPath: database.path + "-wal")
    let before = (files.state(database.path), files.state(wal.path))
    switch before {
    case (.absent, _): return .success([])
    case (.unusable(let why), _), (_, .unusable(let why)): return .failure(ReadError(message: why))
    default: break
    }
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent(scratchPrefix + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let copy = scratch.appendingPathComponent(fileName)
    do {
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
      if case .file = before.1 { try files.copy(wal, URL(fileURLWithPath: copy.path + "-wal")) }
      try files.copy(database, copy)
    } catch {
      return .failure(ReadError(message: "the store could not be copied"))
    }
    guard files.state(database.path) == before.0, files.state(wal.path) == before.1 else {
      return .failure(.changedWhileCopied)
    }
    let copiedWAL = if case .file = before.1 { true } else { false }
    guard isRegularFile(copy.path), !copiedWAL || isRegularFile(copy.path + "-wal") else {
      return .failure(.notARegularFile)
    }
    return query(copy, folders: folders)
  }

  /// Review LOW-1: `copyItem` copies a link as a link, and the copy is opened read-write; through a
  /// link SQLite would write beside Codex's own files. So each copy must be a regular file itself
  /// (`lstat`). `SQLITE_OPEN_NOFOLLOW` is no help: the scratch folder's path runs through `/var`, a
  /// link, and it fails with CANTOPEN there (review LOW-1).
  private static func isRegularFile(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
  }

  /// The copy is ours alone, so it is opened read-write: SQLite then rebuilds its `-shm`, replays a
  /// copied `-wal`, and reads a store that has none. Read-only, a WAL-mode store with no `-wal` (the
  /// store whenever no Codex process holds it open) fails with "unable to open database file" (PP9
  /// defect 1); `immutable=1` would skip a copied `-wal` and miss a row still in it.
  private static func query(_ copy: URL, folders: [String]) -> Result<[String], ReadError> {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      return .failure(ReadError(message: message(db)))
    }
    let marks = Array(repeating: "?", count: max(folders.count, 1)).joined(separator: ",")
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    let sql = "SELECT * FROM threads WHERE cwd IN (\(marks))"
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      return .failure(ReadError(message: message(db)))
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, folder) in (folders.isEmpty ? [""] : folders).enumerated() {
      sqlite3_bind_text(statement, Int32(index + 1), folder, -1, transient)
    }
    var rows: [String] = []
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        guard rows.count < rowLimit else { return .success(rows.sorted() + ["<more>"]) }
        rows.append(fingerprint(statement))
      case SQLITE_DONE:
        return .success(rows.sorted())
      default:
        return .failure(ReadError(message: message(db)))
      }
    }
  }

  /// Every column of the row, by name.
  private static func fingerprint(_ statement: OpaquePointer?) -> String {
    (0..<sqlite3_column_count(statement)).map { column in
      let name = sqlite3_column_name(statement, column).map { String(cString: $0) } ?? "\(column)"
      let value: String =
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: "NULL"
        case SQLITE_BLOB: "<\(sqlite3_column_bytes(statement, column)) bytes>"
        default: sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
      return "\(name)=\(value)"
    }.joined(separator: "\u{0}")
  }

  private static func message(_ db: OpaquePointer?) -> String {
    db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite could not open it"
  }
}
