/// Why this Corc can't mark a playbook's copy removed right now, so the Worktrees sheet removes
/// none (review L7): only the scheduler lock holder writes run records. Each cause says itself
/// (review LOW-3).
public enum PlaybookCopyRemovalBlocker: Equatable, Sendable {
  /// Another Corc holds the scheduler lock.
  case schedulerElsewhere
  /// This Corc is quitting.
  case quitting
  /// The scheduler lock can't be taken; the reason.
  case lockFailed(String)

  /// The row's line, before any removal is tried.
  public var reason: String {
    switch self {
    case .schedulerElsewhere:
      "Another copy of Corc runs the playbooks, so only that one can remove a playbook's copy. Remove it there, "
        + "or quit that one and try again."
    case .quitting: "Corc is quitting, so it can't record that a playbook's copy was removed."
    case .lockFailed(let why):
      "Corc can't take the playbooks' scheduler lock (\(why)), so it can't record that a playbook's copy "
        + "was removed."
    }
  }

  /// What the sheet says when it refuses at the confirm.
  public var refusal: String { reason + " Nothing was removed." }
}
