import Foundation

/// Groups a `GitStatusSnapshot` into the sections an SCM-style sidebar shows. A conflicted file is
/// shown ONLY in `conflicted` (staging/committing over an unresolved conflict is not a normal flow);
/// every other tracked change can appear in BOTH `staged` and `unstaged` — a partially-staged file
/// (index "M", worktree "M") has both a staged version to review and further unstaged edits on top.
public struct GitPanelSections: Equatable, Sendable {
  public let staged: [GitTrackedChange]
  public let unstaged: [GitTrackedChange]
  public let untracked: [String]
  public let conflicted: [GitTrackedChange]

  public init(staged: [GitTrackedChange], unstaged: [GitTrackedChange], untracked: [String], conflicted: [GitTrackedChange]) {
    self.staged = staged
    self.unstaged = unstaged
    self.untracked = untracked
    self.conflicted = conflicted
  }

  /// Nothing to show in any section — conflicted included (an unresolved merge is not clean).
  public var isClean: Bool {
    staged.isEmpty && unstaged.isEmpty && untracked.isEmpty && conflicted.isEmpty
  }

  public static func build(from snapshot: GitStatusSnapshot) -> GitPanelSections {
    var staged: [GitTrackedChange] = []
    var unstaged: [GitTrackedChange] = []
    var untracked: [String] = []
    var conflicted: [GitTrackedChange] = []

    for entry in snapshot.entries {
      switch entry {
      case .untracked(let path):
        untracked.append(path)
      case .tracked(let change):
        if change.isUnmerged {
          conflicted.append(change)
        } else {
          if change.isStaged { staged.append(change) }
          if change.hasUnstagedChanges { unstaged.append(change) }
        }
      }
    }

    return GitPanelSections(staged: staged, unstaged: unstaged, untracked: untracked, conflicted: conflicted)
  }
}
