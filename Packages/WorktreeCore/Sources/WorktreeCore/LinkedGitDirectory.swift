import Foundation

/// Where a linked worktree keeps its own index, HEAD, and reflog: `<main>/.git/worktrees/<name>`,
/// named by the one-line `.git` FILE at the worktree's root. A commit in an agent's copy writes
/// there, not inside the copy — so a watch on the copy's folder alone misses it.
public enum LinkedGitDirectory {
  /// The private git folder of the linked worktree holding `directory`; nil in a main worktree
  /// (its `.git` folder is inside it, so a watch on it already sees commits) or outside any repo.
  public static func find(from directory: String) -> String? {
    var current = PathIdentity.canonical(directory)
    while true {
      let dotGit = current == "/" ? "/.git" : current + "/.git"
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDirectory) {
        guard !isDirectory.boolValue, let contents = try? String(contentsOfFile: dotGit, encoding: .utf8) else {
          return nil
        }
        return parse(dotGitFile: contents, worktreeRoot: current)
      }
      guard current != "/" else { return nil }
      current = (current as NSString).deletingLastPathComponent
    }
  }

  /// `gitdir: <path>` — absolute, or relative to the worktree root (`worktree.useRelativePaths`).
  static func parse(dotGitFile contents: String, worktreeRoot: String) -> String? {
    let prefix = "gitdir: "
    guard let line = contents.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix) else { return nil }
    let path = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    guard !path.isEmpty else { return nil }
    return PathIdentity.canonical(path.hasPrefix("/") ? path : worktreeRoot + "/" + path)
  }
}
