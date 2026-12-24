import Foundation

/// Why nothing can start in a project now: its folder is missing (QA pass 5 B6, review LOW-2). Every
/// place that starts a process in the project's folder follows the one rule,
/// `MissingFolderPresentation.offersNewSessions`: New Shell, New Agent, New Session and ⌘T are not
/// offered, and Relaunch, Launch and Sign In… in a New Session popover or Agents… sheet that was
/// already open are off and say this. Before, those paths stayed on and failed only after the click:
/// `SessionLauncher` checks the folder before it spawns and refuses ("Launch failed: The folder … no
/// longer exists."). Nothing ever ran in a missing folder; this is the up-front answer, in the
/// project's words. An agent in its Own copy follows the rule too: its resume first locks the copy
/// with git, run in the repository's folder — the missing one, for a project opened at its repository
/// root — so it fails at "Couldn't lock the copy" (re-review MED-1).
public enum MissingFolderLaunchGate {
  /// nil while sessions can start; otherwise the reason, as the empty grid says it.
  public static func blockedReason(offersNewSessions: Bool, projectName: String) -> String? {
    offersNewSessions ? nil : "The folder of \(projectName) is missing, so no session can start here."
  }

  /// nil while a grid tile's Relaunch can run; otherwise why not. The project's folder first
  /// (`blockedReason`). Then, for an agent in its Own copy, the folder of the repository the copy
  /// belongs to: its resume locks the copy with git run there. With that folder gone — a project opened
  /// inside a linked worktree whose main repository folder was removed — the click could only fail at
  /// "Couldn't lock the copy" (review-nitssessions round 3). `missingFolders`: the folders found missing
  /// at the last look (`missingFolders(among:)`), so a view never touches the disk.
  public static func relaunchBlockedReason(
    offersNewSessions: Bool, projectName: String, copyRepositoryFolder: String?, missingFolders: Set<String>
  ) -> String? {
    if let reason = blockedReason(offersNewSessions: offersNewSessions, projectName: projectName) { return reason }
    guard let copyRepositoryFolder, missingFolders.contains(copyRepositoryFolder) else { return nil }
    let name = (copyRepositoryFolder as NSString).lastPathComponent
    return "The folder of \(name), this copy's repository, is missing, so this agent can't relaunch."
  }

  /// The folders in `folders` that are not there as folders now. Touches the disk: call it off the
  /// main thread.
  public static func missingFolders(
    among folders: Set<String>, isDirectory: (String) -> Bool = RecentProjects.isDirectory
  ) -> Set<String> {
    folders.filter { !isDirectory($0) }
  }
}
