import Foundation
import GitPanelCore

/// One saved agent session's own copy, as the Git panel needs it — the App maps each saved
/// descriptor that has a worktree to one of these (WorktreeCore does not depend on SessionPaneCore).
public struct SavedCopy: Equatable, Sendable {
  /// The project the agent was launched for (`ProjectContext.id`).
  public let projectID: String
  public let branch: String
  /// The copy's root folder, as `git worktree list` prints it.
  public let worktreePath: String
  /// Where the agent runs: the copy's root plus the project's path inside the repository.
  public let launchDirectory: String

  public init(projectID: String, branch: String, worktreePath: String, launchDirectory: String) {
    self.projectID = projectID
    self.branch = branch
    self.worktreePath = worktreePath
    self.launchDirectory = launchDirectory
  }
}

/// One "Showing:" choice in the Git panel: your folder, or one agent's copy of it.
public struct GitPanelLocation: Equatable, Sendable, Identifiable {
  /// The folder every git call of the panel runs in.
  public let directory: String
  /// The copy's branch; nil for your folder.
  public let branch: String?

  public var id: String { directory }
  public var isYourFolder: Bool { branch == nil }
  public var label: String { branch ?? "Your folder" }
}

/// Builds the Git panel's "Showing:" list: your folder first, then this project's Corc copies
/// sorted by branch. A copy is listed only while its folder exists and git still lists it as a live
/// (not prunable) worktree — the panel must never run git in a folder that is gone.
public enum GitPanelLocations {
  public static func yourFolderOnly(projectDirectory: String) -> [GitPanelLocation] {
    [GitPanelLocation(directory: projectDirectory, branch: nil)]
  }

  /// - Parameters:
  ///   - saved: the saved sessions' copies. A load error shows your folder only — an unreadable
  ///     file says nothing reliable about which copies are Corc's.
  ///   - listed: `git worktree list` of the project; nil when it could not be read, and then only
  ///     the folder check applies (a copy still on disk can still be looked at).
  public static func build(
    projectDirectory: String, saved: Result<[SavedCopy], Error>, listed: [GitWorktree]?,
    directoryExists: (String) -> Bool
  ) -> [GitPanelLocation] {
    let yourFolder = yourFolderOnly(projectDirectory: projectDirectory)
    guard case .success(let copies) = saved else { return yourFolder }
    var seen: [String] = []
    var found: [GitPanelLocation] = []
    for copy in copies where PathIdentity.same(copy.projectID, projectDirectory) {
      guard directoryExists(copy.launchDirectory),
        !PathIdentity.same(copy.launchDirectory, projectDirectory),
        !seen.contains(where: { PathIdentity.same($0, copy.launchDirectory) })
      else { continue }
      var branch = copy.branch
      if let listed {
        guard let entry = listed.first(where: { PathIdentity.same($0.path, copy.worktreePath) }), !entry.isPrunable
        else { continue }
        branch = entry.branch ?? copy.branch
      }
      seen.append(copy.launchDirectory)
      found.append(GitPanelLocation(directory: copy.launchDirectory, branch: branch))
    }
    let sorted = found.sorted {
      ($0.label.lowercased(), $0.directory) < ($1.label.lowercased(), $1.directory)
    }
    return yourFolder + sorted
  }

  /// The choice to show: `selected` while it is still listed, else your folder (always first).
  public static func resolve(selected: String?, in locations: [GitPanelLocation]) -> GitPanelLocation {
    if let selected, let match = locations.first(where: { PathIdentity.same($0.directory, selected) }) {
      return match
    }
    return locations[0]
  }
}
