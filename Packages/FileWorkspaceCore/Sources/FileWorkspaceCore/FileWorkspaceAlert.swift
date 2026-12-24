import Foundation

/// The file workspace's error alert: a title that says what failed, then why (QA pass 5 B7: every
/// error was titled "File Workspace Error"). As in Apple's alerts, the title names the file and the
/// message gives the reason.
public struct FileWorkspaceAlert: Equatable, Sendable {
  public let title: String
  public let message: String

  public init(title: String, message: String) {
    self.title = title
    self.message = message
  }

  /// The project's own folder could not be listed.
  public static func couldNotRead(folder: URL, reason: String) -> FileWorkspaceAlert {
    FileWorkspaceAlert(title: "Couldn't read “\(folder.lastPathComponent)”", message: reason)
  }

  public static func couldNotOpen(_ file: URL, reason: String) -> FileWorkspaceAlert {
    FileWorkspaceAlert(title: "Couldn't open “\(file.lastPathComponent)”", message: reason)
  }

  public static func couldNotSave(_ file: URL, reason: String) -> FileWorkspaceAlert {
    FileWorkspaceAlert(title: "Couldn't save “\(file.lastPathComponent)”", message: reason)
  }

  /// A tree operation (New File, New Folder, Rename, Move to Trash, Delete Permanently, Move) that changed nothing.
  public static func couldNot(_ operation: FileOperation, _ name: String, reason: String) -> FileWorkspaceAlert {
    FileWorkspaceAlert(title: "Couldn't \(operation.rawValue) “\(name)”", message: reason)
  }

  public static let mergedWithConflicts = FileWorkspaceAlert(
    title: "Merged with conflicts", message: "Resolve the <<<<<<< markers in the editor, then save.")

  /// The tree's file operations, as an alert title names them.
  public enum FileOperation: String, Sendable {
    case create
    case rename
    case delete
    case move
  }
}

/// Plain text, not "The operation couldn’t be completed. (FileWorkspaceCore.FileMutationError error 1.)"
/// (QA pass 5 B7).
extension FileMutationError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .invalidName(let name):
      return "“\(name)” can't be used as a name. A name can't be empty or hold “/”, and can't be “.” or “..”."
    case .destinationExists(let url):
      return "“\(url.lastPathComponent)” already exists in “\(url.deletingLastPathComponent().lastPathComponent)”."
    case .sourceNotFound(let url):
      return "“\(url.lastPathComponent)” is no longer there."
    case .destinationNotADirectory(let url):
      return "“\(url.lastPathComponent)” is not a folder."
    case .changedSinceChosen(let url):
      return "“\(url.lastPathComponent)” changed since you chose to delete it. Nothing was deleted."
    case .cannotTrash(let url, let reason):
      return "“\(url.lastPathComponent)” can't be moved to the Trash. \(reason)"
    }
  }
}
