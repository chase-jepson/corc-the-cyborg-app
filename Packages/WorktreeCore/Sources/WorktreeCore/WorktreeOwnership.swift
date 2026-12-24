import Foundation

/// A copy the saved agent sessions record — the only evidence that Corc made a worktree. Built
/// by the app from its saved descriptors (this package does not read them). One copy may be recorded
/// by several saved sessions (a relaunch, or several agents over time).
public struct RecordedCopy: Equatable, Sendable {
  public let path: String
  public let branch: String
  /// The commit the branch was created at.
  public let baseCommit: String
  /// The project folder's branch when the copy was made; nil when it was on a detached HEAD.
  public let baseBranch: String?
  /// The saved sessions that record this copy — and the playbook runs that do (`playbookOwnerIDs`).
  public let agentIDs: [UUID]
  /// Which of `agentIDs` are playbook runs' owners (their run records name the copy), not saved
  /// sessions: no conversation of theirs can be relaunched (review P1).
  public let playbookOwnerIDs: [UUID]

  public init(
    path: String, branch: String, baseCommit: String, baseBranch: String?, agentIDs: [UUID],
    playbookOwnerIDs: [UUID] = []
  ) {
    self.path = path
    self.branch = branch
    self.baseCommit = baseCommit
    self.baseBranch = baseBranch
    self.agentIDs = agentIDs
    self.playbookOwnerIDs = playbookOwnerIDs
  }
}

/// What the saved agent sessions say about copies. `unreadable` (a corrupt or newer-schema file)
/// means Corc can prove nothing is its own, so nothing is owned.
public enum RecordedCopies: Equatable, Sendable {
  case loaded([RecordedCopy])
  case unreadable
}

/// Whether Corc may treat a worktree as its own (§2.6): it lies in `<repo>.worktrees/` AND a
/// saved session records it. The main worktree is never owned. Pure — every path is compared through
/// `PathIdentity`.
public enum WorktreeOwnership: Equatable, Sendable {
  case owned(RecordedCopy)
  case mainWorktree
  /// The saved sessions couldn't be read, so no copy can be proven to be Corc's.
  case savedSessionsUnreadable
  /// Not in the `<repo>.worktrees/` folder (made elsewhere, e.g. by hand or another tool).
  case outsideCopiesFolder
  /// In the copies folder, but no saved session records it.
  case notRecorded

  public var record: RecordedCopy? {
    if case let .owned(record) = self { return record }
    return nil
  }

  public var isOwned: Bool { record != nil }

  /// Cleanup may act on it: an owned copy, or a lost copy (Chase 2026-09-30) — in the copies folder,
  /// saved sessions read, no record. Only these are read deeply; every other worktree is read-only.
  public var isCleanupCandidate: Bool { isOwned || self == .notRecorded }

  /// The branch cleanup keeps for a worktree on `branch`: the recorded one; for a lost copy, the one
  /// it is on (nil when detached — no branch keeps its commits); nil for anything cleanup never removes.
  public func keptBranch(checkedOut branch: String?, isDetached: Bool) -> String? {
    switch self {
    case let .owned(record): record.branch
    case .notRecorded: isDetached ? nil : branch
    case .mainWorktree, .savedSessionsUnreadable, .outsideCopiesFolder: nil
    }
  }

  public static func of(
    worktreePath path: String, repositoryToplevel: String, recorded: RecordedCopies
  ) -> WorktreeOwnership {
    if PathIdentity.same(path, repositoryToplevel) { return .mainWorktree }
    guard case let .loaded(copies) = recorded else { return .savedSessionsUnreadable }
    let root = WorktreeLocation.siblingRoot(repositoryToplevel: repositoryToplevel)
    guard PathIdentity.contains(root, path), !PathIdentity.same(root, path) else { return .outsideCopiesFolder }
    guard let record = copies.first(where: { PathIdentity.same($0.path, path) }) else { return .notRecorded }
    return .owned(record)
  }
}

extension RecordedCopies {
  /// One `RecordedCopy` per folder from one entry per saved session. When several sessions record
  /// the same folder, every agent id (and playbook owner) is kept and the LAST entry's facts win (the
  /// saved list is in save order, so a copy re-made at a reused path is described by its newest record).
  public static func grouping(_ entries: [RecordedCopy]) -> RecordedCopies {
    var copies: [RecordedCopy] = []
    for entry in entries {
      guard let index = copies.firstIndex(where: { PathIdentity.same($0.path, entry.path) }) else {
        copies.append(entry)
        continue
      }
      copies[index] = RecordedCopy(
        path: entry.path, branch: entry.branch, baseCommit: entry.baseCommit, baseBranch: entry.baseBranch,
        agentIDs: copies[index].agentIDs + entry.agentIDs,
        playbookOwnerIDs: copies[index].playbookOwnerIDs + entry.playbookOwnerIDs)
    }
    return .loaded(copies)
  }
}
