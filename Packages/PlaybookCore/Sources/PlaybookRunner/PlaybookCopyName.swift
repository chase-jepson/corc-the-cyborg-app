import WorktreeCore

/// A run audits its own throwaway copy of the repository, made by `WorktreeCreator` from this task
/// name: `playbook-<id>` → branch `cos/playbook-<id>` at `<repo>.worktrees/playbook-<id>` (plan §3.3
/// step 5). The prefix is WorktreeCore's: only a request marked `isPlaybookCopy` gets such a name, so
/// an agent's copy never takes one (review P3).
public enum PlaybookCopyName {
  public static let taskPrefix = WorktreeNaming.playbookLeafPrefix

  public static func taskName(forPlaybookID id: String) -> String {
    taskPrefix + id
  }
}
