/// The line the Worktrees sheet shows on a playbook run's copy (O7). It agrees with the planner
/// (review L2): a copy whose run hasn't released it (`HeldPlaybookCopy.isInUse`) is blocked as in use,
/// so it is never called "kept".
public enum PlaybookCopyNote {
  public static func text(playbookName: String, isRunning: Bool, isInUse: Bool, keptReason: String?) -> String {
    if isRunning { return "Playbook \(playbookName): its audit is running in this copy." }
    if isInUse { return "Playbook \(playbookName): its run is still using this copy." }
    return "Playbook \(playbookName) kept this copy: \(keptReason ?? "its run could not remove it.")"
  }
}
