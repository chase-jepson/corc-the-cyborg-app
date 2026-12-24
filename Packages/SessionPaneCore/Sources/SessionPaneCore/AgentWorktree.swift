import Foundation

/// The agent's own copy of the repository ("Own copy"): a git worktree on a `cos/…` branch in the
/// sibling `<repo>.worktrees/` folder. Every path is canonical (real on-disk path). Recorded in the
/// descriptor so Relaunch resumes inside the same copy and cleanup can tell Corc made it.
/// Mirrors WorktreeCore's `CreatedWorktree` field for field (this package does not depend on git).
public struct AgentWorktree: Codable, Sendable, Equatable, Hashable {
  public let path: String
  public let branch: String
  /// The commit the branch was created at.
  public let baseCommit: String
  /// The project folder's branch when the copy was made; nil when it was on a detached HEAD.
  public let baseBranch: String?
  /// Where the agent runs: the worktree root plus the project folder's path inside the repository.
  public let launchDirectory: String
  /// The common repository's main worktree — where the copy's git commands run.
  public let repositoryToplevel: String

  public init(
    path: String, branch: String, baseCommit: String, baseBranch: String?, launchDirectory: String,
    repositoryToplevel: String
  ) {
    self.path = path
    self.branch = branch
    self.baseCommit = baseCommit
    self.baseBranch = baseBranch
    self.launchDirectory = launchDirectory
    self.repositoryToplevel = repositoryToplevel
  }
}
