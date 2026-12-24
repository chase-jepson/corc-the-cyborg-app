import Darwin
import Foundation

/// A problem that leaves the data safe: the app logs it and shows no notice.
public enum DataFolderWarning: Equatable, Sendable {
  /// A flush failed — the record's own, or the parent's after the rename and the link: what it covers may not
  /// survive a power loss yet.
  case flushFailed(code: Int32)
  /// The link at the old name was not made; the next launch tries again.
  case linkFailed(code: Int32)
  /// The record was not written, so the theme switch does not run.
  case recordFailed(code: Int32)
  /// After a failed rename, the record written into the old folder could not be taken back. `read` still
  /// ignores it there (it names the new folder), so no theme switch follows.
  case recordCleanupFailed(code: Int32)
}

/// What one launch did about the data folder.
public struct DataFolderOutcome: Equatable, Sendable {
  /// The row that applied. `migrate` means the folder moved; a move that failed is `failed`.
  public let row: DataFolderRow
  /// The folder for this run: install it with `CommandOSDataFolder.install(resolved:)`.
  public let folder: URL
  /// This launch made the link at the old name.
  public let madeLink: Bool
  public let warnings: [DataFolderWarning]

  public init(row: DataFolderRow, folder: URL, madeLink: Bool = false, warnings: [DataFolderWarning] = []) {
    self.row = row
    self.folder = folder
    self.madeLink = madeLink
    self.warnings = warnings
  }
}

/// The data folder's one rename, `CommandOS` → `corc-the-cyborg` (plan §4.2, T3), run at launch before
/// anything reads the folder. `applicationSupport` is always given: this Mac's folder, or a fake one under
/// `--corc-migration-root`, or a test's own.
///
/// The decision is `DataFolderResolution`'s; this runs its effects through `fileSystem`. The move is one
/// `renamex_np(old, new, RENAME_EXCL)` on one volume, so a crash leaves the old folder or the new one, never
/// half of each; nothing is copied or deleted. The old folder's `run/agent.lock` is tried without waiting
/// and held from before the decision until the move is done, then released, so the bridge can take it.
///
/// The steps, under the lock, after the decision: the record goes into the OLD folder first, so the rename
/// carries it with the data in the same atomic step (a crash right after the rename keeps it). Then the
/// rename; then at once the relative link at the old name, with no call between, so a deferred instance
/// that makes the old folder again finds the link, never a free name (review-r1 S2); then ONE flush of the
/// parent for both names. A failed rename takes the record back out of the old folder. A failed link or
/// record is a warning: the data is already safe, and the next launch makes a missing link.
///
/// `run()` resolves once: a later call returns the first outcome and touches nothing.
public final class DataFolderMigration: @unchecked Sendable {
  public let applicationSupport: URL
  public let kind: DataFolderLaunchKind
  private let otherAppRunning: Bool
  private let appCommit: String
  private let fileSystem: any DataFolderFileSystem
  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var outcome: DataFolderOutcome?

  /// `otherAppRunning`: another running app with this app's bundle id (the app reads NSWorkspace).
  /// `appCommit`: the build's commit, for the record.
  public init(
    applicationSupport: URL, kind: DataFolderLaunchKind, otherAppRunning: Bool, appCommit: String,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem(), now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.applicationSupport = applicationSupport
    self.kind = kind
    self.otherAppRunning = otherAppRunning
    self.appCommit = appCommit
    self.fileSystem = fileSystem
    self.now = now
  }

  public var oldFolder: URL { CommandOSDataFolder.url(inApplicationSupport: applicationSupport) }
  public var newFolder: URL { CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport) }
  /// The running app's claim on the old folder: `AgentStateCore`'s `AgentDataLayout.bridgeLockFile`, built
  /// from its `runFolderName` and `bridgeLockFileName`. This package cannot import AgentStateCore (it has no
  /// dependencies), so a test pins these names to that source.
  public var lockFile: URL {
    oldFolder.appendingPathComponent(Self.runFolderName, isDirectory: true)
      .appendingPathComponent(Self.lockFileName, isDirectory: false)
  }

  /// `AgentDataLayout.runFolderName`.
  static let runFolderName = "run"
  /// `AgentDataLayout.bridgeLockFileName`.
  static let lockFileName = "agent.lock"

  /// The folder for this run, resolved on the first call. Never waits.
  public func run() -> DataFolderOutcome {
    lock.withLock {
      if let outcome { return outcome }
      let resolved = resolve()
      outcome = resolved
      return resolved
    }
  }

  private func resolve() -> DataFolderOutcome {
    if let given = DataFolderResolution.given(kind) { return apply(given) }
    let first = look()
    guard DataFolderResolution.needsOtherInstanceCheck(kind, disk: first) else {
      let signals = DataFolderOtherInstance(lock: .notChecked, otherAppRunning: otherAppRunning)
      return apply(DataFolderResolution.decide(kind, disk: first, otherInstance: signals))
    }
    let (state, hold) = tryLock()
    // LOAD-BEARING ORDER: the lock is held through the second look, the decision and every effect (the record,
    // the rename, the link), and released only after them, so no other instance can claim the old folder
    // mid-move. `withExtendedLifetime` keeps the hold alive to the end: an optimized build may otherwise end
    // its life after its last use, and its `deinit` releases the lock.
    return withExtendedLifetime(hold) {
      defer { hold?.release() }
      // The decision is made on what is there while the lock is held.
      let signals = DataFolderOtherInstance(lock: state, otherAppRunning: otherAppRunning)
      return apply(DataFolderResolution.decide(kind, disk: look(), otherInstance: signals))
    }
  }

  private func look() -> DataFolderDisk {
    DataFolderDisk.look(inApplicationSupport: applicationSupport, fileSystem: fileSystem)
  }

  private func tryLock() -> (DataFolderLockState, DataFolderLockHold?) {
    switch fileSystem.tryLock(lockFile.path) {
    case .taken(let hold): (.free, hold)
    case .noLockFile: (.free, nil)
    case .held: (.held, nil)
    case .failed(let code): (.checkFailed(code: code), nil)
    }
  }

  private func apply(_ decision: DataFolderDecision) -> DataFolderOutcome {
    switch decision.action {
    case .none: DataFolderOutcome(row: decision.row, folder: folder(decision.place))
    case .completeLink: completeLink(decision)
    case .migrate: migrate()
    }
  }

  private func folder(_ place: DataFolderPlace) -> URL {
    switch place {
    case .old: oldFolder
    case .new: newFolder
    case .given(let folder): folder
    }
  }

  /// The folder moved on an earlier launch, and the old name is free: make the link.
  private func completeLink(_ decision: DataFolderDecision) -> DataFolderOutcome {
    var warnings: [DataFolderWarning] = []
    let madeLink = link(&warnings)
    if madeLink { flushParent(&warnings) }
    return DataFolderOutcome(row: decision.row, folder: newFolder, madeLink: madeLink, warnings: warnings)
  }

  private func migrate() -> DataFolderOutcome {
    var warnings: [DataFolderWarning] = []
    let placed = placeRecord(&warnings)
    do throws(DataFolderIOError) {
      try fileSystem.renameExclusive(from: oldFolder.path, to: newFolder.path)
    } catch {
      if let placed { takeBack(placed, &warnings) }
      return DataFolderOutcome(row: .failed(.renameFailed(code: error.code)), folder: oldFolder, warnings: warnings)
    }
    // The link at once, with no call between: the old name never stands free for a deferred instance to
    // make a new, empty folder there. Then one flush for both names.
    let madeLink = link(&warnings)
    flushParent(&warnings)
    return DataFolderOutcome(row: .migrate, folder: newFolder, madeLink: madeLink, warnings: warnings)
  }

  /// What the record left in the old folder, so a failed rename can take it back.
  private struct PlacedRecord {
    /// An older record's bytes (a move before a go-back); nil when there was none.
    let previous: Data?
    /// `migration/` was made for it.
    let madeFolder: Bool
  }

  private var oldRecordFolder: URL {
    oldFolder.appendingPathComponent(DataFolderMigrationRecord.folderName, isDirectory: true)
  }

  /// Writes the record into the OLD folder, so the rename carries it. nil, with a warning, when it can't:
  /// `migration/` there is a link or a file (never followed), or a write fails.
  private func placeRecord(_ warnings: inout [DataFolderWarning]) -> PlacedRecord? {
    let madeFolder: Bool
    switch fileSystem.entry(at: oldRecordFolder.path) {
    case .absent: madeFolder = true
    case .folder: madeFolder = false
    case .unreadable(let code):
      warnings.append(.recordFailed(code: code))
      return nil
    case .link, .other:
      warnings.append(.recordFailed(code: ENOTDIR))
      return nil
    }
    let file = DataFolderMigrationRecord.url(inDataFolder: oldFolder).path
    let previous: Data?
    let bytes: Data
    do {
      previous = try fileSystem.readFile(at: file)
      bytes = try record(after: previous).encoded()
    } catch {
      warnings.append(.recordFailed(code: (error as? DataFolderIOError)?.code ?? EINVAL))
      return nil
    }
    do throws(DataFolderIOError) {
      try fileSystem.writeFile(bytes, named: DataFolderMigrationRecord.fileName, inFolder: oldRecordFolder.path)
    } catch {
      // A write can fail AFTER the file is in place (its trailing flush). Then the record IS there, and a
      // failed rename must still take it back: report the flush, not a missing record.
      if (try? fileSystem.readFile(at: file)) == bytes {
        warnings.append(.flushFailed(code: error.code))
        return PlacedRecord(previous: previous, madeFolder: madeFolder)
      }
      warnings.append(.recordFailed(code: error.code))
      if madeFolder { try? fileSystem.removeEmptyFolder(at: oldRecordFolder.path) }
      return nil
    }
    return PlacedRecord(previous: previous, madeFolder: madeFolder)
  }

  /// This move's record. `themeSwitched` stays true when an older record in the old folder says the switch ran:
  /// a rename undone by hand (Help) keeps the settings, so the theme Chase picked after the switch is never
  /// switched again (review-rn2 L2). No older record, one that says false, or one that can't be read: false.
  private func record(after previous: Data?) -> DataFolderMigrationRecord {
    let switched = previous.flatMap { try? DataFolderMigrationRecord.decoded($0) }?.themeSwitched ?? false
    return DataFolderMigrationRecord(
      from: oldFolder.path, to: newFolder.path, time: now(), appCommit: appCommit, themeSwitched: switched)
  }

  /// After a failed rename, the old folder as it was: the older record back, or none.
  private func takeBack(_ placed: PlacedRecord, _ warnings: inout [DataFolderWarning]) {
    do throws(DataFolderIOError) {
      if let previous = placed.previous {
        try fileSystem.writeFile(previous, named: DataFolderMigrationRecord.fileName, inFolder: oldRecordFolder.path)
        return
      }
      try fileSystem.removeFile(at: DataFolderMigrationRecord.url(inDataFolder: oldFolder).path)
      if placed.madeFolder { try fileSystem.removeEmptyFolder(at: oldRecordFolder.path) }
    } catch {
      warnings.append(.recordCleanupFailed(code: error.code))
    }
  }

  /// The RELATIVE link at the old name: it keeps resolving if the whole Application Support folder moves.
  private func link(_ warnings: inout [DataFolderWarning]) -> Bool {
    do throws(DataFolderIOError) {
      try fileSystem.makeLink(at: oldFolder.path, target: CommandOSDataFolder.renamedFolderName)
    } catch {
      warnings.append(.linkFailed(code: error.code))
      return false
    }
    return true
  }

  private func flushParent(_ warnings: inout [DataFolderWarning]) {
    do throws(DataFolderIOError) {
      try fileSystem.flushFolder(applicationSupport.path)
    } catch {
      warnings.append(.flushFailed(code: error.code))
    }
  }
}
