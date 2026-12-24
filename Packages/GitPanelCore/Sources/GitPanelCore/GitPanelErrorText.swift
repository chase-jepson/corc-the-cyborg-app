import Foundation

/// Plain text for a git panel error. Never a raw `NSError` dump ("Error Domain=NSCocoaErrorDomain…"),
/// which is what a missing folder used to show.
public enum GitPanelErrorText {
  /// `directoryExists` is asked first: git cannot run in a folder that is gone, and the reason is the
  /// folder, not whatever the process launch reported.
  public static func message(
    for error: Error, directory: URL, directoryExists: (String) -> Bool = GitPanelErrorText.isDirectory
  ) -> String {
    if !directoryExists(directory.path) { return missingFolder(directory) }
    if let description = (error as? LocalizedError)?.errorDescription { return description }
    return (error as NSError).localizedDescription
  }

  public static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  public static func missingFolder(_ directory: URL) -> String {
    "The folder “\(directory.lastPathComponent)” no longer exists. It may have been moved or deleted."
  }

  /// git refused because the folder is in no repository ("fatal: not a git repository …").
  public static func isNotARepository(_ error: Error) -> Bool {
    guard let failure = error as? GitProcessFailure else { return false }
    return failure.standardError.localizedCaseInsensitiveContains("not a git repository")
  }

  public static func notARepository(_ directory: URL) -> String {
    "“\(directory.lastPathComponent)” isn't a Git repository."
  }
}
