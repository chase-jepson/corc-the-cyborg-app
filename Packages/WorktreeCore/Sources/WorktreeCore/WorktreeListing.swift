import Foundation
import GitPanelCore

/// `git worktree list` output that has been checked before anything is decided from it. Its first
/// entry is always the repository's main worktree; a "successful" listing without it means git's
/// output was lost (empty or cut off), and reading that as "this copy isn't listed" could unlock,
/// keep, or remove the wrong thing. So it throws instead.
enum WorktreeListing {
  static func parse(_ data: Data, repositoryToplevel: String) throws -> [GitWorktree] {
    let listed = GitWorktreeListParser.parse(data)
    guard let main = listed.first, PathIdentity.same(main.path, repositoryToplevel) else {
      throw WorktreeError.gitFailed(standardError: "git worktree list didn't list the main worktree \(repositoryToplevel).")
    }
    return listed
  }

  /// The listed worktrees that have `branch` checked out, as canonical folders. Names are compared
  /// ignoring case: on a case-insensitive disk two spellings can be one branch file (fail safe).
  static func folders(checkingOut branch: String, in listed: [GitWorktree]) -> [String] {
    listed.filter { $0.branch?.caseInsensitiveCompare(branch) == .orderedSame }.map { PathIdentity.canonical($0.path) }
  }
}
