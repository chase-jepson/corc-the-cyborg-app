import Foundation

/// Why a copy can't be removed. Each one has a plain-English `message` for the Worktrees sheet.
public enum WorktreeBlocker: Equatable, Sendable {
  case notOwned(WorktreeOwnership)
  case notListed
  /// The folder is gone but git still records the worktree (it still holds its branch).
  case folderMissing
  case processesRunning([Int32])
  case lockedByRunningAgent(UUID)
  /// P2: a recorded agent (a saved session's pane, or a playbook run that hasn't released the copy) is
  /// running, and the copy isn't locked by it — e.g. made and recorded, but not locked yet.
  case inUseByRunningAgent(UUID)
  case lockedByOther(reason: String?)
  case changedFiles([String])
  /// O2: untracked files block — there is no remove-anyway.
  case untrackedFiles([String])
  /// O2 / §3b B1: a plain `worktree remove` deletes gitignored files silently, so they block too.
  case ignoredFiles([String])
  /// Files marked assume-unchanged / skip-worktree: their edits are invisible to `status`.
  case hiddenChanges([String])
  /// Git couldn't read all of the copy (e.g. a folder without read permission), so what removal
  /// would lose is unknown.
  case unreadableContents([String])
  /// M1: the folder (as inspected, listed, or recorded) is a symbolic link — removal could hit a
  /// different folder.
  case symlinkedFolder([String])
  /// M1: git lists this folder more than once.
  case ambiguousListing
  /// M1: the recorded path now resolves somewhere else.
  case recordedPathMoved(String)
  /// M2: commits only this copy's HEAD reflog reaches.
  case commitsOnlyHere([String])
  /// M2: refs private to this copy (`refs/worktree/…`).
  case worktreeOnlyRefs([String])
  /// L3: submodules — `worktree remove` can't remove them and would stop part-way.
  case submodules([String])
  /// §3b B2: commits made on a detached HEAD are lost on remove.
  case detachedHead
  case differentBranch(expected: String, actual: String?)
  case headNotAtBranchTip
  case branchMissing(String)
  case operationInProgress([WorktreeOperation])

  public var message: String {
    switch self {
    case let .notOwned(ownership):
      switch ownership {
      case .mainWorktree: return "This is your main folder, not a copy."
      case .savedSessionsUnreadable:
        return "Corc can't read its saved sessions, so it can't tell which copies it made."
      case .outsideCopiesFolder, .notRecorded, .owned: return "Corc didn't make this copy."
      }
    case .notListed: return "Git no longer lists this copy."
    case .folderMissing: return "The copy's folder is gone, but git still records it."
    case let .processesRunning(pids):
      return "Something is still running in this copy (\(Self.processList(pids))). Quit it first."
    case .lockedByRunningAgent: return "An agent is still running in this copy."
    case .inUseByRunningAgent: return "An agent or playbook run is still using this copy."
    case let .lockedByOther(reason):
      // A Corc agent's lock reason is an id; it tells Chase nothing, so it isn't shown.
      if WorktreeLocker.agentID(fromReason: reason) != nil { return "A Corc agent's lock is still on this copy." }
      return "The copy is locked" + (reason.map { " (\($0))" } ?? "") + "."
    case let .changedFiles(paths): return "It has uncommitted changes: " + Self.pathList(paths)
    case let .untrackedFiles(paths): return "It has files git doesn't track: " + Self.pathList(paths)
    case let .ignoredFiles(paths):
      return "It has ignored files (like .env or node_modules) that removing would delete: " + Self.pathList(paths)
    case let .hiddenChanges(paths):
      return "Git was told to ignore changes to some files (assume-unchanged or skip-worktree), "
        + "so edits to them could be lost: " + Self.pathList(paths)
    case let .unreadableContents(warnings):
      return "Git couldn't read everything in this copy: " + (warnings.first ?? "no details") + "."
    case let .symlinkedFolder(paths):
      return "The copy's folder is a symbolic link (\(Self.pathList(paths))), so Corc can't be sure "
        + "which folder it would delete."
    case .ambiguousListing:
      return "Git lists this folder more than once, so Corc can't tell which copy it is."
    case let .recordedPathMoved(path):
      return "The saved path \(path) now leads to a different folder, so Corc won't remove it."
    case let .commitsOnlyHere(commits):
      return "It has commits only this copy remembers (not on any branch): "
        + Self.pathList(commits.map { String($0.prefix(8)) }) + ". Put them on a branch first."
    case let .worktreeOnlyRefs(refs):
      return "It has refs only this copy keeps: " + Self.pathList(refs)
    case let .submodules(paths):
      return "It contains submodules (\(Self.pathList(paths))). Corc can't remove copies with submodules yet."
    case .detachedHead:
      return "It isn't on its branch (detached HEAD), so commits made there would be lost."
    case let .differentBranch(expected, actual):
      return "It's on \(actual ?? "no branch") instead of \(expected)."
    case .headNotAtBranchTip: return "Its checkout doesn't match the tip of its branch."
    case let .branchMissing(branch): return "Its branch \(branch) no longer exists."
    case let .operationInProgress(operations):
      return "It's in the middle of " + operations.map(\.label).joined(separator: " and ") + "."
    }
  }

  private static let maxListedItems = 5

  private static func pathList(_ paths: [String]) -> String {
    let shown = paths.prefix(maxListedItems).joined(separator: ", ")
    let more = paths.count - maxListedItems
    return more > 0 ? "\(shown), and \(more) more" : shown
  }

  private static func processList(_ pids: [Int32]) -> String {
    (pids.count == 1 ? "process " : "processes ") + pids.map(String.init).joined(separator: ", ")
  }
}

/// Why "Also delete branch" isn't offered.
public enum WorktreeBranchKeepReason: Equatable, Sendable {
  /// O3: not merged into its base.
  case notMerged
  /// A lost copy: nothing shows Corc made its branch (it may be `main`), so it is never deleted.
  case noSavedSession
  /// Checked out in these other worktrees (the main folder included). A compare-and-delete doesn't
  /// check other worktrees, so deleting would leave them on a branch that no longer exists.
  case checkedOutElsewhere([String])
  /// H1: its history log keeps commits that deleting it would lose.
  case historyLogKeepsCommits
}

/// Exactly what a removal will do, for the confirm step.
public struct WorktreeRemovalPreview: Equatable, Sendable {
  /// The exact folder that will be deleted.
  public let path: String
  public let branch: String
  public let branchTip: String
  public let baseLabel: String
  public let isMerged: Bool
  public let unmergedCommitCount: Int
  /// O1: removal is final — the saved agents' conversations can no longer be relaunched.
  public let conversationResumable: Bool
  /// The saved sessions that ran in this copy. Empty for a lost copy (no saved session records it).
  public let agentIDs: [UUID]
  /// Which of `agentIDs` are playbook runs (`RecordedCopy.playbookOwnerIDs`).
  public let playbookOwnerIDs: [UUID]
  /// A lock left by an agent that isn't running; the removal releases it first.
  public let staleLockAgent: UUID?
  /// Commits (e.g. earlier versions from amends or rebases) that only the branch's history log
  /// keeps; deleting the branch would lose them.
  public let lostIfBranchDeleted: [String]
  /// Other worktrees that have the branch checked out (`WorktreeInspection.branchCheckedOutElsewhere`).
  public let branchCheckedOutElsewhere: [String]

  /// Nil when "Also delete branch" may be offered: a merged branch of a recorded copy that no other
  /// worktree has checked out and whose deletion loses nothing (O3, H1).
  public var branchKeepReason: WorktreeBranchKeepReason? {
    if !isMerged { return .notMerged }
    if !hasSavedSessions { return .noSavedSession }
    if !branchCheckedOutElsewhere.isEmpty { return .checkedOutElsewhere(branchCheckedOutElsewhere) }
    if !lostIfBranchDeleted.isEmpty { return .historyLogKeepsCommits }
    return nil
  }

  public var canDeleteBranch: Bool { branchKeepReason == nil }

  /// False for a lost copy: no saved session records it, so no conversation of it can be relaunched.
  public var hasSavedSessions: Bool { !agentIDs.isEmpty }

  /// Why "Also delete branch" isn't offered; nil when it is, or when the branch isn't merged (the
  /// summary already says so).
  public var branchDeletionUnavailableReason: String? {
    switch branchKeepReason {
    case nil, .notMerged?: return nil
    case .noSavedSession?: return "The branch can't be deleted here: no saved session shows Corc made it."
    case let .checkedOutElsewhere(paths)?:
      return "The branch can't be deleted here: it's checked out in " + paths.joined(separator: ", ") + "."
    case .historyLogKeepsCommits?:
      return "The branch can't be deleted here: its history log keeps earlier commits that would be lost."
    }
  }

  /// Plain-English lines for the confirm sheet.
  public var summary: [String] {
    var lines = ["Deletes the folder \(path)."]
    if isMerged {
      lines.append("Keeps the branch \(branch) (already merged into \(baseLabel))"
        + (canDeleteBranch ? " unless you also delete it." : "."))
    } else {
      let commits = unmergedCommitCount == 1 ? "1 commit" : "\(unmergedCommitCount) commits"
      lines.append("Keeps the branch \(branch) and its \(commits) not in \(baseLabel).")
    }
    if staleLockAgent != nil {
      lines.append("Releases a lock left by an agent that is no longer running.")
    }
    return lines + recorderLines
  }

  /// What removal means for whoever recorded the copy: an agent's conversation can't be relaunched; a
  /// playbook run has no conversation, and its report stays (review P1).
  private var recorderLines: [String] {
    guard hasSavedSessions else {
      return ["No saved session points to this copy, so there is no agent conversation to relaunch."]
    }
    var lines: [String] = []
    if agentIDs.contains(where: { !playbookOwnerIDs.contains($0) }) {
      lines.append("The agent's conversation in this copy can no longer be relaunched.")
    }
    if !playbookOwnerIDs.isEmpty {
      lines.append("This copy belongs to a playbook run. The run's report and findings stay in Playbooks.")
    }
    return lines
  }
}

public enum WorktreeCleanupPlan: Equatable, Sendable {
  case ready(WorktreeRemovalPreview)
  /// Unmerged commits: removal needs a second, explicit confirmation (the branch is kept).
  case needsApproval(WorktreeRemovalPreview)
  case blocked([WorktreeBlocker])

  public var preview: WorktreeRemovalPreview? {
    switch self {
    case let .ready(preview), let .needsApproval(preview): preview
    case .blocked: nil
    }
  }
}

/// Decides from an inspection alone (pure). Blocks on anything a removal could lose or break;
/// unmerged commits need an extra confirmation; everything else is ready.
///
/// Removable kinds: a copy a saved session records (owned), and — Chase 2026-09-30 — a lost copy: in
/// the copies folder with the saved sessions readable, but no record of it (`.notRecorded`). A lost
/// copy has no recorded branch, so the branch it is on is the one removal keeps, and every other
/// check applies unchanged. Every other ownership stays blocked.
public enum WorktreeCleanupPlanner {
  public static func plan(_ inspection: WorktreeInspection) -> WorktreeCleanupPlan {
    let record = inspection.ownership.record
    guard inspection.ownership.isCleanupCandidate else { return .blocked([.notOwned(inspection.ownership)]) }
    guard inspection.isListed else { return .blocked([.notListed]) }
    guard inspection.exists, !inspection.isPrunable else { return .blocked([.folderMissing]) }
    let identity = identityBlockers(inspection.identity, recordedPath: record?.path ?? inspection.path)
    guard identity.isEmpty else { return .blocked(identity) }

    let keptBranch = inspection.ownership.keptBranch(
      checkedOut: inspection.branch, isDetached: inspection.isDetached)
    var blockers = activityBlockers(inspection) + contentBlockers(inspection.contents)
    blockers += checkoutBlockers(inspection, keptBranch: keptBranch)
    if !inspection.operations.isEmpty { blockers.append(.operationInProgress(inspection.operations)) }
    guard blockers.isEmpty, let keptBranch, let tip = inspection.branchTip, let merge = inspection.merge else {
      return .blocked(blockers)
    }
    let preview = WorktreeRemovalPreview(
      path: inspection.path, branch: keptBranch, branchTip: tip, baseLabel: merge.baseLabel,
      isMerged: merge.isMerged, unmergedCommitCount: merge.unmergedCommitCount, conversationResumable: false,
      agentIDs: record?.agentIDs ?? [], playbookOwnerIDs: record?.playbookOwnerIDs ?? [],
      staleLockAgent: staleLockAgent(inspection.lock),
      lostIfBranchDeleted: inspection.contents.lostIfBranchDeleted,
      branchCheckedOutElsewhere: inspection.branchCheckedOutElsewhere)
    return merge.isMerged ? .ready(preview) : .needsApproval(preview)
  }

  private static func activityBlockers(_ inspection: WorktreeInspection) -> [WorktreeBlocker] {
    var blockers: [WorktreeBlocker] = []
    if !inspection.processIDs.isEmpty { blockers.append(.processesRunning(inspection.processIDs)) }
    switch inspection.lock {
    case .unlocked, .agent(_, isRunning: false): break
    case let .agent(agent, isRunning: true): blockers.append(.lockedByRunningAgent(agent))
    case let .other(reason): blockers.append(.lockedByOther(reason: reason))
    }
    // P2: running counts, lock or no lock. A running agent holding the lock is already reported above.
    let isLockedByRunningAgent = if case .agent(_, isRunning: true) = inspection.lock { true } else { false }
    if !isLockedByRunningAgent, let agent = inspection.runningAgents.first {
      blockers.append(.inUseByRunningAgent(agent))
    }
    return blockers
  }

  private static func contentBlockers(_ contents: WorktreeContents) -> [WorktreeBlocker] {
    var blockers: [WorktreeBlocker] = []
    if !contents.changed.isEmpty { blockers.append(.changedFiles(contents.changed)) }
    if !contents.untracked.isEmpty { blockers.append(.untrackedFiles(contents.untracked)) }
    if !contents.ignored.isEmpty { blockers.append(.ignoredFiles(contents.ignored)) }
    if !contents.hidden.isEmpty { blockers.append(.hiddenChanges(contents.hidden)) }
    if !contents.readWarnings.isEmpty { blockers.append(.unreadableContents(contents.readWarnings)) }
    if !contents.onlyHereCommits.isEmpty { blockers.append(.commitsOnlyHere(contents.onlyHereCommits)) }
    if !contents.worktreeRefs.isEmpty { blockers.append(.worktreeOnlyRefs(contents.worktreeRefs)) }
    if !contents.submodules.isEmpty { blockers.append(.submodules(contents.submodules)) }
    return blockers
  }

  /// M1: nothing else about the copy is trusted until its folder is provably the recorded one (or,
  /// for a lost copy, the listed one).
  private static func identityBlockers(_ identity: WorktreeIdentity, recordedPath: String) -> [WorktreeBlocker] {
    var blockers: [WorktreeBlocker] = []
    if !identity.symlinks.isEmpty { blockers.append(.symlinkedFolder(identity.symlinks)) }
    if identity.matchingListings > 1 { blockers.append(.ambiguousListing) }
    if !identity.isRecordedPathExact { blockers.append(.recordedPathMoved(recordedPath)) }
    return blockers
  }

  /// §3b B2: HEAD must be the tip of the kept branch, on that branch, not detached. A lost copy with
  /// no branch to keep is blocked as detached.
  private static func checkoutBlockers(_ inspection: WorktreeInspection, keptBranch: String?) -> [WorktreeBlocker] {
    guard let keptBranch else { return [.detachedHead] }
    guard let tip = inspection.branchTip else { return [.branchMissing(keptBranch)] }
    if inspection.isDetached { return [.detachedHead] }
    if inspection.branch != keptBranch {
      return [.differentBranch(expected: keptBranch, actual: inspection.branch)]
    }
    return inspection.head == tip ? [] : [.headNotAtBranchTip]
  }

  private static func staleLockAgent(_ lock: WorktreeLockState) -> UUID? {
    if case let .agent(agent, isRunning: false) = lock { return agent }
    return nil
  }
}
