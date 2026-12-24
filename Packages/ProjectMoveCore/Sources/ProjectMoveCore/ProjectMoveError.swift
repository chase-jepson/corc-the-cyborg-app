import Darwin
import Foundation

/// Why the re-key refused or stopped; `description` is the plain line the headless mode prints. A refusal
/// before the first change of stored data leaves it as it was. A stop after one leaves the run's record
/// (`migration/move-<stamp>.json`), and the next `--go` of the same plan goes on from it.
public enum ProjectMoveError: Error, Equatable, Sendable, CustomStringConvertible {
  // The move itself.
  case notAFullPath(String)
  case dotInPath(String)
  case folderAboveMissing(String)
  case volumeUnknown(String)
  case twoVolumes
  case sameOrNested
  // The stored state.
  case appRunning(String)
  case ledgerInUse(String)
  case lockCheckFailed(String, Int32)
  case lockFailed(String, String)
  case dataFolderUnusable(String, String)
  case unreadableFile(String, String)
  case unreadableSessions(String)
  case unreadableState(String)
  case unreadableRun(String, String)
  case unlistedFolder(String)
  case oneKeyTwoWays(String, [String])
  case twoFoldersOneKey(String, [String])
  case newKeyFolderExists(String)
  case twoRecordsOneKey(String)
  // The records of earlier runs.
  case unreadableRecord(String)
  case unfinishedRun(String, String)
  case oldStateBack(String)
  case cannotResume(String, String, String)
  // The dry run.
  case oldFolderMissing(String)
  case newFolderAlreadyThere(String)
  case repositoryUnreadable(String, String)
  case planFileExists(String)
  case planFileUnreadable(String, String)
  // The run.
  case planChanged
  case newKeyDiffers(String)
  case oldFolderStillThere(String)
  case newFolderMissing(String)
  case differentRepository(String)
  case fileChanged(String)
  case rekeyNotExact(String)
  case writeFailed(String, Int32)
  case storeFailed(String, String)
  case defaultsFailed(String)
  case residueFound([String])

  public var description: String {
    switch self {
    case .notAFullPath(let path): "\(path) is not a full path."
    case .dotInPath(let path): "\(path) has a . or .. in it."
    case .folderAboveMissing(let path): "The folder above \(path) is not there."
    case .volumeUnknown(let path): "Can't tell whether the volume of \(path) ignores case."
    case .twoVolumes: "The old and new folders are on different volumes."
    case .sameOrNested: "The new folder is the old one, or one of them is inside the other."
    case .appRunning(let path): "Corc the Cyborg is running: it holds \(path). Quit it, then try again."
    case .ledgerInUse(let path):
      "Something still writes messages in \(path): Corc the Cyborg, or an agent it started. Quit them, then try again."
    case .lockCheckFailed(let path, let code): "Can't check the lock \(path): \(Self.reason(code))."
    case .lockFailed(let path, let reason): "Can't check the lock \(path): \(reason)"
    case .dataFolderUnusable(let path, let reason): "The data folder \(path) can't be used: \(reason)"
    case .unreadableFile(let path, let reason): "\(path) can't be read: \(reason)."
    case .unreadableSessions(let reason): "The saved sessions file can't be read: \(reason)"
    case .unreadableState(let reason): "The Playbooks state file can't be read: \(reason)"
    case .unreadableRun(let path, let reason): "A run record can't be read (\(path)): \(reason)"
    case .unlistedFolder(let path): "A folder of run records can't be listed: \(path)"
    case .oneKeyTwoWays(let key, let targets):
      "One stored key would move two ways: \(key) → \(targets.joined(separator: " and "))."
    case .twoFoldersOneKey(let key, let folders):
      "Two stored folders would move to one key: \(folders.joined(separator: " and ")) → \(key)."
    case .newKeyFolderExists(let path): "\(path) is already there."
    case .twoRecordsOneKey(let key): "Two playbook records would get one key: \(key)."
    case .unreadableRecord(let path): "The record of an earlier re-key can't be read: \(path)."
    case .unfinishedRun(let record, let plan):
      "An earlier re-key stopped part way (its record: \(record)). Finish it first: run --go again with its plan, \(plan)."
    case .oldStateBack(let record):
      "This plan already ran to the end (its record: \(record)), but old paths are stored again. Run the dry run again."
    case .cannotResume(let record, let step, let reason):
      "The re-key that stopped part way can't go on: it can't tell whether its step \"\(step)\" was done (\(reason)). "
        + "Its record, with every step done so far: \(record)."
    case .oldFolderMissing(let path): "\(path) is not there."
    case .newFolderAlreadyThere(let path): "\(path) is already there."
    case .repositoryUnreadable(let path, let reason): "Can't read the repository at \(path): \(reason)"
    case .planFileExists(let path): "\(path) is already there. Give a new file for the plan."
    case .planFileUnreadable(let path, let reason): "The saved plan can't be used (\(path)): \(reason)"
    case .planChanged: "The stored data changed since the dry run. Nothing was changed. Run the dry run again."
    case .newKeyDiffers(let project):
      "Once moved, the messages of \(project) would be looked for under another key than the plan gives them. "
        + "Nothing was changed."
    case .oldFolderStillThere(let path): "\(path) is still there. Move the code folder first."
    case .newFolderMissing(let path): "\(path) is not there. Move the code folder first."
    case .differentRepository(let path): "\(path) is a different repository: its first commit is not the one in the plan."
    case .fileChanged(let path): "\(path) changed after the plan was checked."
    case .rekeyNotExact(let path):
      "\(path) was left as it is: its re-keyed record would not keep every other field the same."
    case .writeFailed(let path, let code): "Could not write \(path): \(Self.reason(code))."
    case .storeFailed(let path, let reason): "\(path) was not changed: \(reason)"
    case .defaultsFailed(let reason): "The settings of Corc the Cyborg could not be changed: \(reason)"
    case .residueFound(let problems): "Old paths or keys are still there: " + problems.joined(separator: " ")
    }
  }

  static func reason(_ code: Int32) -> String { String(cString: strerror(code)) }
}
