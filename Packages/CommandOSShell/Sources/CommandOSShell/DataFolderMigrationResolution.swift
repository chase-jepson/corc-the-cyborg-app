import Foundation

/// What is at one of the data folder's two names, by `lstat`: a link is a link, never what it points to.
public enum DataFolderEntry: Equatable, Sendable {
  case absent
  case folder
  /// A symbolic link and its target exactly as stored.
  case link(target: String)
  /// A file, socket, pipe or device.
  case other
  /// `lstat` (or `readlink`) failed with something other than "no such file": what is there is unknown.
  case unreadable(code: Int32)
}

/// What is on disk at the old name and the new name, at one moment.
public struct DataFolderDisk: Equatable, Sendable {
  public let old: DataFolderEntry
  public let new: DataFolderEntry
  /// Both names are real folders and the new one holds a valid record of a move INTO it
  /// (`DataFolderMigrationRecord.read` finds one): the data moved, and the old folder came back later.
  public let newHoldsMoveRecord: Bool

  public init(old: DataFolderEntry, new: DataFolderEntry, newHoldsMoveRecord: Bool = false) {
    self.old = old
    self.new = new
    self.newHoldsMoveRecord = newHoldsMoveRecord
  }

  /// Both names under `applicationSupport`, looked at now. The new folder's record is read only when both
  /// are real folders, the one case it decides; a record that can't be read counts as none.
  public static func look(inApplicationSupport applicationSupport: URL, fileSystem: any DataFolderFileSystem)
    -> DataFolderDisk
  {
    let newFolder = CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport)
    let old = fileSystem.entry(at: CommandOSDataFolder.url(inApplicationSupport: applicationSupport).path)
    let new = fileSystem.entry(at: newFolder.path)
    let holdsRecord =
      old == .folder && new == .folder
      && (try? DataFolderMigrationRecord.read(inDataFolder: newFolder, fileSystem: fileSystem)) != nil
    return DataFolderDisk(old: old, new: new, newHoldsMoveRecord: holdsRecord)
  }
}

/// The non-blocking try-lock of the old folder's `run/agent.lock`, the running app's claim on its folder.
public enum DataFolderLockState: Equatable, Sendable {
  /// Not tried: the move was not possible when the disk was first looked at.
  case notChecked
  /// Taken (and held until the move is done), or there is no lock file, so no app holds one.
  case free
  /// Another process holds it.
  case held
  /// The try failed (the lock file is a link, not a file, or could not be opened): whether an app holds it is
  /// unknown.
  case checkFailed(code: Int32)
}

/// The two signals of another instance (plan §4.2 step 1, LOW-4). Either one defers the move.
public struct DataFolderOtherInstance: Equatable, Sendable {
  public let lock: DataFolderLockState
  /// Another running app of THIS app, whatever its build: the Release id `dev.commandos.app` and the Debug id
  /// `dev.commandos.app.debug` both count. The app reads it from NSWorkspace for both ids (RN2); this package
  /// has no AppKit.
  public let otherAppRunning: Bool

  public init(lock: DataFolderLockState, otherAppRunning: Bool) {
    self.lock = lock
    self.otherAppRunning = otherAppRunning
  }
}

/// Which kind of launch resolves the folder. The app decides it from the build and its flags.
public enum DataFolderLaunchKind: Equatable, Sendable {
  /// A Debug run with `--commandos-data-folder`: that folder, never a move.
  case debugOverride(URL)
  /// A snapshot run: its own folder, never a move.
  case snapshotRun(URL)
  /// Any other Debug run: where the data is now, never a move (no lane's Debug run moves the real folder).
  case debugWithoutMigrationRoot
  /// A Release run on this Mac's folder, or a Debug run under `--corc-migration-root` on a fake one: the move
  /// may run.
  case migrating
}

/// Which of the two names holds the data.
public enum DataFolderSide: Equatable, Sendable {
  case old
  case new
}

/// The folder a decision uses.
public enum DataFolderPlace: Equatable, Sendable {
  case old
  case new
  case given(URL)
}

/// What a decision does to the disk.
public enum DataFolderAction: Equatable, Sendable {
  case none
  /// Make the relative link at the old name: the folder already moved, and the old name is free.
  case completeLink
  /// Rename the old folder to the new name, then make the link and the record.
  case migrate
}

/// Why the move waits for a later launch.
public enum DataFolderDeferral: Equatable, Sendable {
  case lockHeld
  case otherAppRunning
  case lockCheckFailed(code: Int32)
  case lockNotChecked
}

/// Why neither folder is touched and the user is told: the disk is in a state the app does not repair. The
/// run uses the old folder while it is a real folder (`bothPresent`), else the new name.
public enum DataFolderConflict: Equatable, Sendable {
  /// The old name is a real folder and something (an empty folder, a link, a file) is at the new name. The
  /// old folder, which holds the data, is used.
  case bothPresent
  /// Both names are real folders, and the NEW one holds the record of a move into it: the data moved, and a
  /// folder came back at the old name later (say the link failed, then a writer made it). The new folder, which
  /// holds the data, is used.
  case oldFolderAfterMove
  /// The old name is a link this app did not make. It is never followed or deleted.
  case foreignLink(target: String)
  /// The old name is this app's link, but no real folder is at the new name.
  case linkWithoutNewFolder
  /// The old name is a file or something else that is not a folder.
  case oldIsNotAFolder
  /// The new name is a link or a file, not a real folder.
  case newIsNotAFolder
}

/// Why the folder stays where it is this launch; the next launch tries again.
public enum DataFolderFailure: Equatable, Sendable {
  /// What is at a name could not be read.
  case couldNotInspect(DataFolderSide, code: Int32)
  /// The rename failed (`EEXIST`, `EXDEV`, `EPERM` …): nothing moved.
  case renameFailed(code: Int32)
}

/// One row of the plan's §4.2 table: which applied, and why.
public enum DataFolderRow: Equatable, Sendable {
  case debugOverride
  case snapshotRun
  case debugWithoutMigrationRoot
  /// Neither name is on disk: the writers make the new folder.
  case freshInstall
  /// The new folder is there, and the old name is free or this app's link.
  case alreadyMoved
  /// The old folder moves to the new name. In an outcome, the move is done.
  case migrate
  case deferred(DataFolderDeferral)
  case conflict(DataFolderConflict)
  case failed(DataFolderFailure)
}

/// What one launch does about the data folder, before anything is done.
public struct DataFolderDecision: Equatable, Sendable {
  public let row: DataFolderRow
  /// The folder the run uses; for `migrate`, the folder after the move.
  public let place: DataFolderPlace
  public let action: DataFolderAction

  public init(row: DataFolderRow, place: DataFolderPlace, action: DataFolderAction) {
    self.row = row
    self.place = place
    self.action = action
  }
}

/// The plan's §4.2 table as pure functions of what is on disk and the other-instance signals. Fail closed:
/// a state the table does not name moves nothing.
public enum DataFolderResolution {
  /// Where the data is now: the old folder while it is a real folder, whatever is at the new name (a conflict
  /// keeps the old one), else the new one. One exception: when the new folder holds the record of a move into
  /// it, the data is there, though a folder came back at the old name. When either name can't be read, the old
  /// one: never send a writer to a new folder unseen. Every row but the move resolves to this same folder, so
  /// a read before install and the installed folder agree (MUST-4).
  public static func whereTheDataIsNow(_ disk: DataFolderDisk) -> DataFolderSide {
    switch (disk.old, disk.new) {
    case (.unreadable, _), (_, .unreadable): .old
    case (.folder, .folder) where disk.newHoldsMoveRecord: .new
    case (.folder, _): .old
    default: .new
    }
  }

  /// Rows that need no disk: the folder is given.
  public static func given(_ kind: DataFolderLaunchKind) -> DataFolderDecision? {
    switch kind {
    case .debugOverride(let folder): DataFolderDecision(row: .debugOverride, place: .given(folder), action: .none)
    case .snapshotRun(let folder): DataFolderDecision(row: .snapshotRun, place: .given(folder), action: .none)
    case .debugWithoutMigrationRoot, .migrating: nil
    }
  }

  /// Whether the other-instance signals decide this launch: only when the move is possible.
  public static func needsOtherInstanceCheck(_ kind: DataFolderLaunchKind, disk: DataFolderDisk) -> Bool {
    kind == .migrating && disk.old == .folder && disk.new == .absent
  }

  /// The row for this launch.
  public static func decide(
    _ kind: DataFolderLaunchKind, disk: DataFolderDisk, otherInstance: DataFolderOtherInstance
  ) -> DataFolderDecision {
    if let given = given(kind) { return given }
    guard kind == .migrating else {
      let place: DataFolderPlace = whereTheDataIsNow(disk) == .old ? .old : .new
      return DataFolderDecision(row: .debugWithoutMigrationRoot, place: place, action: .none)
    }
    switch (disk.old, disk.new) {
    case (.unreadable(let code), _): return failed(.couldNotInspect(.old, code: code))
    case (_, .unreadable(let code)): return failed(.couldNotInspect(.new, code: code))
    case (.absent, let new): return withoutOldFolder(new: new)
    case (.link(let target), let new): return oldIsLink(target: target, new: new)
    case (.other, _): return conflict(.oldIsNotAFolder)
    case (.folder, .absent): return oldFolderAlone(otherInstance)
    case (.folder, .folder) where disk.newHoldsMoveRecord: return conflict(.oldFolderAfterMove, place: .new)
    case (.folder, _): return conflict(.bothPresent, place: .old)
    }
  }

  private static func withoutOldFolder(new: DataFolderEntry) -> DataFolderDecision {
    switch new {
    case .absent: DataFolderDecision(row: .freshInstall, place: .new, action: .none)
    case .folder: DataFolderDecision(row: .alreadyMoved, place: .new, action: .completeLink)
    default: conflict(.newIsNotAFolder)
    }
  }

  private static func oldIsLink(target: String, new: DataFolderEntry) -> DataFolderDecision {
    guard target == CommandOSDataFolder.renamedFolderName else { return conflict(.foreignLink(target: target)) }
    guard new == .folder else { return conflict(.linkWithoutNewFolder) }
    return DataFolderDecision(row: .alreadyMoved, place: .new, action: .none)
  }

  /// The old folder is there and the new name is free: the move runs only when no other instance shows.
  private static func oldFolderAlone(_ otherInstance: DataFolderOtherInstance) -> DataFolderDecision {
    guard let deferral = deferral(otherInstance) else {
      return DataFolderDecision(row: .migrate, place: .new, action: .migrate)
    }
    return DataFolderDecision(row: .deferred(deferral), place: .old, action: .none)
  }

  /// A held lock first, then the running app, then a lock that could not be checked.
  private static func deferral(_ otherInstance: DataFolderOtherInstance) -> DataFolderDeferral? {
    if otherInstance.lock == .held { return .lockHeld }
    if otherInstance.otherAppRunning { return .otherAppRunning }
    switch otherInstance.lock {
    case .free: return nil
    case .held: return .lockHeld
    case .checkFailed(let code): return .lockCheckFailed(code: code)
    case .notChecked: return .lockNotChecked
    }
  }

  private static func conflict(_ reason: DataFolderConflict, place: DataFolderPlace = .new) -> DataFolderDecision {
    DataFolderDecision(row: .conflict(reason), place: place, action: .none)
  }

  private static func failed(_ reason: DataFolderFailure) -> DataFolderDecision {
    DataFolderDecision(row: .failed(reason), place: .old, action: .none)
  }
}
