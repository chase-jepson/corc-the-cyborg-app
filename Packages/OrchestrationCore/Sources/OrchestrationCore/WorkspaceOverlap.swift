import Foundation

/// Whether a folder is already being worked in by a live agent — the P1 default ("Own copy" when
/// another agent is live in your folder) and the P7 confirm. Two folders overlap when they are the
/// same folder or one contains the other: both agents would edit the same files. Compared by real
/// path (`CanonicalFolder`): /tmp vs /private/tmp, a symlink, or a different letter case on a
/// case-insensitive disk is still the same folder. A sibling `<repo>.worktrees/…` copy never
/// overlaps `<repo>` — the containment check is on whole path components.
public enum WorkspaceOverlap {
  /// The P7 confirm's words. "Open", not "working": it asks whenever another agent is live in the
  /// folder, also while that agent waits on Chase (QA 2026-09-30).
  public static let warningTitle = "Another agent is already open in this folder"
  public static let warningMessage = "Two agents in one folder can overwrite each other's changes."
  /// Its buttons besides Cancel — New Session's, and an ask's "Use <other>" (in the lane or in History).
  public static let useOwnCopyTitle = "Use Own Copy"
  public static let launchInFolderAnywayTitle = "Launch in Your Folder Anyway"

  public static func isOccupied(_ folder: String, byAnyOf liveLaunchDirectories: [String]) -> Bool {
    let target = CanonicalFolder.path(folder)
    return liveLaunchDirectories.contains { overlaps(target, CanonicalFolder.path($0)) }
  }

  private static func overlaps(_ lhs: String, _ rhs: String) -> Bool {
    lhs == rhs || contains(lhs, rhs) || contains(rhs, lhs)
  }

  private static func contains(_ ancestor: String, _ path: String) -> Bool {
    path.hasPrefix(ancestor == "/" ? "/" : ancestor + "/")
  }
}
