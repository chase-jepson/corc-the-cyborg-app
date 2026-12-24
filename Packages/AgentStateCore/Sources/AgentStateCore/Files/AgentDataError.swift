import Darwin
import Foundation

/// Why a data-folder path, folder, lock or socket was refused. `description` is the plain reason.
public enum AgentDataError: Error, Equatable, Sendable, CustomStringConvertible {
  case notAbsolute(String)
  /// A `.` or `..` component, or an empty path.
  case unsafePath(String)
  /// The data folder lies inside a project folder; its data would end up in the project (§3.7).
  case insideProject(dataFolder: String, project: String)
  case notAFolder(String)
  /// A folder that must be this user's alone is not (the `/private/tmp` socket folder).
  case notPrivate(path: String, reason: String)
  /// `--commandos-data-folder` with no path after it.
  case missingDataFolderValue
  /// A socket file another live process serves: it is never removed (A14).
  case socketInUse(String)
  /// Something other than a socket sits where the bridge socket goes: it is never removed.
  case notASocket(String)
  /// The bridge-socket claim was released, or its lock file was removed or replaced.
  case claimReleased
  case writeFailed(String, Int32)

  public var description: String {
    switch self {
    case .notAbsolute(let path): "\(path) is not a full path."
    case .unsafePath(let path): "\(path) is not a plain folder path."
    case .insideProject(let dataFolder, let project):
      "The data folder \(dataFolder) is inside the project \(project); Corc keeps its data out of projects."
    case .notAFolder(let path): "\(path) is not a folder."
    case .notPrivate(let path, let reason): "\(path) can't be used: \(reason)."
    case .missingDataFolderValue: "--commandos-data-folder needs a folder path after it."
    case .socketInUse(let path): "Another copy of Corc is using \(path)."
    case .notASocket(let path): "\(path) is not a socket, so Corc left it alone."
    case .claimReleased: "This copy of Corc no longer holds the bridge socket."
    case .writeFailed(let path, let code): "Could not write \(path): \(String(cString: strerror(code)))."
    }
  }
}
