import Foundation

/// A git operation left half-done in a worktree. Removing the worktree would throw away its state
/// (and, for a rebase, commits that exist only on a detached HEAD).
public enum WorktreeOperation: String, Equatable, Sendable, CaseIterable {
  case rebase
  case merge
  case cherryPick
  case revert
  case bisect

  public var label: String {
    switch self {
    case .rebase: "a rebase"
    case .merge: "a merge"
    case .cherryPick: "a cherry-pick"
    case .revert: "a revert"
    case .bisect: "a bisect"
    }
  }
}

/// Who holds a worktree's `git worktree lock`.
public enum WorktreeLockState: Equatable, Sendable {
  case unlocked
  /// Locked by Corc for an agent (`WorktreeLocker.reason`). `isRunning` is whether that agent
  /// is live right now; a lock whose agent isn't is orphaned (left by a crash or a quit).
  case agent(UUID, isRunning: Bool)
  /// Locked by someone else (by hand, or another tool), with git's lock reason if any.
  case other(reason: String?)
}

/// What removing the copy would do to its branch, measured against the base it was made from.
public struct WorktreeMergeState: Equatable, Sendable {
  /// The ref "merged" was measured against: `refs/heads/<base>` or, when there is no base branch,
  /// the commit the copy was made from.
  public let base: String
  /// Short, human form of `base` ("main", or the commit's first 8 characters).
  public let baseLabel: String
  /// The commit `base` pointed to when inspected.
  public let baseCommit: String
  /// The branch tip is an ancestor of the base (`merge-base --is-ancestor`). Pushing does NOT count.
  public let isMerged: Bool
  /// Commits on the branch that the base doesn't have.
  public let unmergedCommitCount: Int

  public init(base: String, baseLabel: String, baseCommit: String, isMerged: Bool, unmergedCommitCount: Int) {
    self.base = base
    self.baseLabel = baseLabel
    self.baseCommit = baseCommit
    self.isMerged = isMerged
    self.unmergedCommitCount = unmergedCommitCount
  }
}

/// Whether the folder cleanup would act on is exactly the one a saved session recorded (M1).
public struct WorktreeIdentity: Equatable, Sendable {
  /// The inspected, listed, or recorded path that is itself a symbolic link.
  public let symlinks: [String]
  /// How many `git worktree list` entries are this folder. Anything but 1 is ambiguous (0 = not
  /// listed, which blocks on its own).
  public let matchingListings: Int
  /// The recorded path still resolves to itself (it was stored canonical). False when something on
  /// the path (e.g. the copy's folder) was replaced by a symlink.
  public let isRecordedPathExact: Bool

  public init(symlinks: [String], matchingListings: Int, isRecordedPathExact: Bool) {
    self.symlinks = symlinks
    self.matchingListings = matchingListings
    self.isRecordedPathExact = isRecordedPathExact
  }

  public var isSafe: Bool { symlinks.isEmpty && matchingListings <= 1 && isRecordedPathExact }
}

/// Everything cleanup needs to know about one worktree, read at one moment. Two inspections are
/// equal only if nothing that matters moved — `WorktreeRemover` refuses when the one it re-reads
/// right before removing differs from the one the user approved.
public struct WorktreeInspection: Equatable, Sendable {
  /// Canonical path.
  public let path: String
  public let repositoryToplevel: String
  public let ownership: WorktreeOwnership
  /// Git still lists the worktree.
  public let isListed: Bool
  /// The folder is on disk.
  public let exists: Bool
  /// Git lists the worktree but its folder is gone. It still holds its branch.
  public let isPrunable: Bool
  public let head: String?
  /// Checked-out branch (short name); nil when detached.
  public let branch: String?
  public let isDetached: Bool
  public let lock: WorktreeLockState
  public let identity: WorktreeIdentity
  /// Filled for owned and lost copies only (other worktrees are shown read-only and never read deeply).
  public let contents: WorktreeContents
  public let operations: [WorktreeOperation]
  /// Processes (anyone's that this user can see) working inside the folder.
  public let processIDs: [Int32]
  /// The recorded agents (saved sessions or playbook runs) that are running right now, whether or not
  /// the copy is locked yet: a copy is recorded before `git worktree add` and locked after it (P2).
  public let runningAgents: [UUID]
  /// Tip of the branch removal keeps: the recorded one, or for a lost copy the one it is on. Nil when
  /// there is none (not owned or lost, a lost copy on a detached HEAD) or the branch is gone.
  public let branchTip: String?
  /// Nil when `branchTip` is.
  public let merge: WorktreeMergeState?
  /// Other worktrees (the main folder included) that have the kept branch checked out, canonical.
  /// Deleting the branch would pull it out from under them, so it is never offered then.
  public let branchCheckedOutElsewhere: [String]

  public init(
    path: String, repositoryToplevel: String, ownership: WorktreeOwnership, isListed: Bool, exists: Bool,
    isPrunable: Bool, head: String?, branch: String?, isDetached: Bool, lock: WorktreeLockState,
    identity: WorktreeIdentity = WorktreeIdentity(symlinks: [], matchingListings: 1, isRecordedPathExact: true),
    contents: WorktreeContents, operations: [WorktreeOperation], processIDs: [Int32], runningAgents: [UUID] = [],
    branchTip: String?, merge: WorktreeMergeState?, branchCheckedOutElsewhere: [String] = []
  ) {
    self.path = path
    self.repositoryToplevel = repositoryToplevel
    self.ownership = ownership
    self.isListed = isListed
    self.exists = exists
    self.isPrunable = isPrunable
    self.head = head
    self.branch = branch
    self.isDetached = isDetached
    self.lock = lock
    self.identity = identity
    self.contents = contents
    self.operations = operations
    self.processIDs = processIDs
    self.runningAgents = runningAgents
    self.branchTip = branchTip
    self.merge = merge
    self.branchCheckedOutElsewhere = branchCheckedOutElsewhere
  }

  /// A lost copy (Chase 2026-09-30): in the copies folder, listed, on disk, and the saved sessions
  /// were read, but none records it. Cleanup may remove it when it is clean.
  public var isLostCopy: Bool { ownership == .notRecorded && isListed && exists && !isPrunable }
}
