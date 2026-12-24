import Foundation

/// Where agent worktrees live: `<parent of repo>/<repo name>.worktrees/<leaf>` — a sibling of the
/// repository, never inside it, so the main checkout's `git status`, file watchers, and search never
/// see the copies.
public enum WorktreeLocation {
  public static let rootSuffix = ".worktrees"

  /// `repositoryToplevel` is the MAIN worktree of the common repository (not a linked worktree the
  /// project happens to be opened from). Refuses a root that would lie inside the repository or
  /// inside any existing worktree (e.g. a repository nested in another checkout of itself).
  public static func root(repositoryToplevel: String, existingWorktrees: [String]) throws -> String {
    let toplevel = PathIdentity.canonical(repositoryToplevel)
    let root = siblingRoot(repositoryToplevel: toplevel)
    let enclosing = [toplevel] + existingWorktrees
    guard !enclosing.contains(where: { PathIdentity.contains($0, root) }) else {
      throw WorktreeError.worktreeRootInsideRepository(path: root)
    }
    return root
  }

  /// `<parent>/<repo name>.worktrees`, canonical, with no safety checks — for recognising copies that
  /// already exist (ownership), never for choosing where to create one (use `root`).
  public static func siblingRoot(repositoryToplevel: String) -> String {
    let toplevel = PathIdentity.canonical(repositoryToplevel)
    let parent = (toplevel as NSString).deletingLastPathComponent
    let name = (toplevel as NSString).lastPathComponent
    return PathIdentity.canonical((parent as NSString).appendingPathComponent(name + rootSuffix))
  }

  public static func path(root: String, folderName: String) -> String {
    (root as NSString).appendingPathComponent(folderName)
  }
}
