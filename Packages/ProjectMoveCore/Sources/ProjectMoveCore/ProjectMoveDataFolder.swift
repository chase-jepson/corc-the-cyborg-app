import CommandOSShell
import Darwin
import Foundation

/// The data folder MV2's headless mode re-keys. The mode exits before the app's launch path, so it never moves
/// or installs a folder: it reads the disk as R1 reads it before a launch (`DataFolderDisk.look`, `lstat` only)
/// and asks R1's table what a launch of the installed app would find there. It goes on only when exactly one
/// real data folder holds the data:
/// - the new folder (`corc-the-cyborg`), with the old name free or this app's own link to it;
/// - the old folder (`CommandOS`) alone: the data is there now, and the move a later launch makes carries the
///   re-keyed state with it in one rename.
///
/// Every other state refuses, as R1's launch would not use it either: two folders, a link this app did not
/// make, this app's link with no folder behind it, something that is not a folder, a name that can't be read,
/// or no data folder at all.
///
/// A Debug build never reads this Mac's folder: it re-keys only a test data folder given with
/// `--commandos-data-folder`. A Release build refuses that flag.
public enum ProjectMoveDataFolder {
  public static func resolve(
    isDebugBuild: Bool, override: String?, applicationSupport: URL,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem()
  ) -> Result<URL, ProjectMoveDataFolderProblem> {
    if let override {
      guard isDebugBuild else { return .failure(.overrideInRelease) }
      return given(override)
    }
    guard !isDebugBuild else { return .failure(.debugNeedsOverride) }
    let old = CommandOSDataFolder.url(inApplicationSupport: applicationSupport)
    let new = CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport)
    let disk = DataFolderDisk.look(inApplicationSupport: applicationSupport, fileSystem: fileSystem)
    // As if no other instance ran: the re-key's own lock checks refuse a running app.
    let decision = DataFolderResolution.decide(
      .migrating, disk: disk, otherInstance: DataFolderOtherInstance(lock: .free, otherAppRunning: false))
    switch decision.row {
    case .alreadyMoved: return .success(new)
    case .migrate: return .success(old)
    case .freshInstall: return .failure(.noDataFolder(applicationSupport.path))
    case .conflict(let conflict): return .failure(problem(conflict, old: old.path, new: new.path))
    case .failed(.couldNotInspect(let side, let code)): return .failure(.unreadable(side == .old ? old.path : new.path, code))
    case .failed, .deferred, .debugOverride, .snapshotRun, .debugWithoutMigrationRoot:
      return .failure(.unknownState(old.path, new.path))
    }
  }

  /// The test data folder: a full path to a real folder (not a link).
  private static func given(_ path: String) -> Result<URL, ProjectMoveDataFolderProblem> {
    let parts = path.split(separator: "/")
    guard path.hasPrefix("/"), !parts.isEmpty, !parts.contains("."), !parts.contains("..") else {
      return .failure(.overrideNotAFullPath(path))
    }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return .failure(.overrideNotAFolder(path)) }
    return .success(URL(fileURLWithPath: path, isDirectory: true))
  }

  private static func problem(_ conflict: DataFolderConflict, old: String, new: String) -> ProjectMoveDataFolderProblem {
    switch conflict {
    case .bothPresent: .bothPresent(old, new)
    case .oldFolderAfterMove: .oldFolderAfterMove(old, new)
    case .foreignLink(let target): .foreignLink(old, target)
    case .linkWithoutNewFolder: .linkWithoutNewFolder(old, new)
    case .oldIsNotAFolder: .notAFolder(old)
    case .newIsNotAFolder: .notAFolder(new)
    }
  }
}

/// Why the mode can't tell which data folder to re-key. It refuses before anything is read or written.
public enum ProjectMoveDataFolderProblem: Error, Equatable, Sendable, CustomStringConvertible {
  case overrideInRelease
  case debugNeedsOverride
  case overrideNotAFullPath(String)
  case overrideNotAFolder(String)
  case noDataFolder(String)
  case bothPresent(String, String)
  case oldFolderAfterMove(String, String)
  case foreignLink(String, String)
  case linkWithoutNewFolder(String, String)
  case notAFolder(String)
  case unreadable(String, Int32)
  case unknownState(String, String)

  public var description: String {
    let flag = CommandOSDataFolder.overrideArgument
    return switch self {
    case .overrideInRelease: "\(flag) works only in Debug builds."
    case .debugNeedsOverride: "A Debug build re-keys only a test data folder: give \(flag) <folder>."
    case .overrideNotAFullPath(let path): "\(path.prefix(200)) is not a full path."
    case .overrideNotAFolder(let path): "\(path.prefix(200)) is not a folder."
    case .noDataFolder(let folder): "Corc the Cyborg has no data folder in \(folder)."
    case .bothPresent(let old, let new): "Two data folders are there, \(old) and \(new): it can't tell which one to re-key."
    case .oldFolderAfterMove(let old, let new): "\(old) is there again, but the data moved to \(new)."
    case .foreignLink(let old, let target): "\(old) is a link that Corc the Cyborg did not make (to \(target))."
    case .linkWithoutNewFolder(let old, let new): "\(old) links to \(new), but \(new) is not a folder."
    case .notAFolder(let path): "\(path) is not a folder."
    case .unreadable(let path, let code): "Can't tell what is at \(path): \(String(cString: strerror(code)))."
    case .unknownState(let old, let new): "Can't tell which data folder to re-key: \(old) or \(new)."
    }
  }
}
