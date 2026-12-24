import Foundation
import GitPanelCore

/// The toolbar's "Worktrees (N)": the worktrees git lists that `ProjectCopyRule` calls this project's
/// copies — exactly the rows the Worktrees sheet lists under "This project's copies" (review W1).
/// QA 2026-09-30: counting the saved sessions alone read 0 for a project whose copies' records were
/// gone, so it counts from git's list. Counting grants nothing: only an owned or lost copy can be
/// removed, and only when the cleanup planner finds it clean.
public enum WorktreeCopyCount {
  public static func count(
    listed: [GitWorktree], repositoryToplevel: String, projectFolders: [String], recorded: RecordedCopies,
    projectAgentIDs: Set<UUID>, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> Int {
    listed.filter { worktree in
      ProjectCopyRule.isProjectCopy(
        path: worktree.path, isPrunable: worktree.isPrunable, exists: exists(worktree.path),
        ownership: WorktreeOwnership.of(
          worktreePath: worktree.path, repositoryToplevel: repositoryToplevel, recorded: recorded),
        repositoryToplevel: repositoryToplevel, projectAgentIDs: projectAgentIDs, projectFolders: projectFolders)
    }.count
  }
}

/// Whether a worktree git lists is one of this project's copies: the one rule behind both the
/// toolbar's count and the sheet's "This project's copies" (review W1 — they used to differ for a copy
/// whose folder is gone, and for saved sessions that can't be read). A copy is:
/// - in the repository's copies folder (`<repo>.worktrees/`), so never the main worktree or one made
///   elsewhere;
/// - on disk and not prunable — a copy whose folder is gone (prunable, or locked so git can't say so)
///   can't be removed; the sheet lists it read-only with the other worktrees;
/// - not, and not holding, a project Corc knows (`projectFolders`: the open one and the recent
///   ones) — removing it would delete that project;
/// - recorded by one of `projectAgentIDs`, or by nobody (a lost copy, Chase 2026-09-30), or — when the
///   saved sessions can't be read — anyone's: nothing proves whose, so it is listed (read-only, with
///   why) and counted, never hidden.
public enum ProjectCopyRule {
  public static func isProjectCopy(
    path: String, isPrunable: Bool, exists: Bool, ownership: WorktreeOwnership, repositoryToplevel: String,
    projectAgentIDs: Set<UUID>, projectFolders: [String]
  ) -> Bool {
    let root = WorktreeLocation.siblingRoot(repositoryToplevel: repositoryToplevel)
    guard PathIdentity.contains(root, path), !PathIdentity.same(root, path), exists, !isPrunable,
      !WorktreeInventory.isProjectInside(path, projectFolders: projectFolders)
    else { return false }
    switch ownership {
    case let .owned(record): return record.agentIDs.contains(where: projectAgentIDs.contains)
    case .notRecorded, .savedSessionsUnreadable: return true
    case .mainWorktree, .outsideCopiesFolder: return false
    }
  }
}
