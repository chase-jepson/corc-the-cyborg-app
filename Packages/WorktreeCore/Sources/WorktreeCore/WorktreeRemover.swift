import Foundation
import CommandOSShell
import GitPanelCore

/// What the user approved in the Worktrees sheet.
public struct WorktreeRemovalRequest: Equatable, Sendable {
  /// The inspection the preview was built from. Removal refuses if the copy no longer matches it.
  public let approved: WorktreeInspection
  /// The second confirmation for unmerged commits ("Remove anyway").
  public let acceptsUnmergedCommits: Bool
  /// "Also delete branch" — honoured only for a merged branch.
  public let deletesBranch: Bool

  public init(approved: WorktreeInspection, acceptsUnmergedCommits: Bool = false, deletesBranch: Bool = false) {
    self.approved = approved
    self.acceptsUnmergedCommits = acceptsUnmergedCommits
    self.deletesBranch = deletesBranch
  }
}

public enum WorktreeRemovalError: Error, Equatable, Sendable {
  /// The copy changed since it was inspected (a new commit, file, process, lock...). Nothing was
  /// touched; look again.
  case stateChanged
  case blocked([WorktreeBlocker])
  /// Unmerged commits and no second confirmation.
  case needsApproval(unmergedCommitCount: Int)
  /// "Also delete branch" was asked for a branch that isn't merged.
  case branchNotMerged(String)
  /// "Also delete branch" was asked, but deleting it would lose commits only its history log keeps.
  case branchDeletionWouldLoseCommits(String)
  /// "Also delete branch" was asked for a lost copy's branch, which is never deleted.
  case branchOfLostCopy(String)
  /// "Also delete branch" was asked for a branch other worktrees have checked out.
  case branchCheckedOutElsewhere(branch: String, paths: [String])
  case unlockFailed(standardError: String)
  case removeFailed(standardError: String)
  /// Checking the copy took too long and git was stopped. Nothing was removed.
  case timedOut(seconds: String)
  /// `worktree remove` started and stopped part-way. The branch and its commits are safe; the folder
  /// may be half-deleted and git may still list the copy. The saved sessions are marked removed.
  case partiallyRemoved(path: String, branch: String, repositoryToplevel: String, isFolderGone: Bool, standardError: String)

  public var message: String {
    switch self {
    case .stateChanged:
      return "The copy changed since you looked at it, so nothing was removed. Review it again."
    case let .blocked(blockers):
      return "The copy can't be removed: " + blockers.map(\.message).joined(separator: " ")
    case let .needsApproval(count):
      return "The branch has \(count) unmerged commit\(count == 1 ? "" : "s"). Confirm removing the copy anyway."
    case let .branchNotMerged(branch):
      return "The branch \(branch) isn't merged, so Corc won't delete it."
    case let .branchDeletionWouldLoseCommits(branch):
      return "Deleting the branch \(branch) would lose earlier commits only its history log keeps, "
        + "so Corc won't delete it."
    case let .branchOfLostCopy(branch):
      return "No saved session shows Corc made the branch \(branch), so Corc won't delete it."
    case let .branchCheckedOutElsewhere(branch, paths):
      return "The branch \(branch) is checked out in \(paths.joined(separator: ", ")), so Corc won't delete it."
    case let .unlockFailed(standardError):
      return "Couldn't release the stale lock on the copy, so nothing was removed." + Self.gitSaid(standardError)
    case let .removeFailed(standardError):
      return "Git couldn't remove the copy." + Self.gitSaid(standardError)
    case let .timedOut(seconds):
      return "Checking the copy took longer than \(seconds), so Corc stopped git. Nothing was removed."
    case let .partiallyRemoved(path, branch, toplevel, isFolderGone, standardError):
      let check = isFolderGone
        ? "The folder is gone."
        : "Part of the folder \(path) is left. Check it holds nothing you need, then delete it in Finder."
      return "Git stopped part-way through removing the copy. Its branch \(branch) and commits are safe. "
        + check + " Then run this in Terminal so git forgets the copy:\n"
        + "git -C \(Self.shellQuoted(toplevel)) worktree prune" + Self.gitSaid(standardError)
    }
  }

  private static func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
  }

  private static func gitSaid(_ standardError: String) -> String {
    let detail = WorktreeError.detail(standardError)
    return detail.isEmpty ? "" : " Git said: \(detail)"
  }
}

/// What happened to the branch after the folder was removed. Each "kept" case is its own cause, so
/// the sheet says the real one (review L3).
public enum WorktreeBranchOutcome: Equatable, Sendable {
  case kept
  case deleted
  /// The folder is gone but git couldn't check or delete the branch (e.g. it moved); it is kept.
  case keptBecauseDeleteFailed(standardError: String)
  /// The folder is gone, but the fresh look right before the delete found the branch still in use:
  /// checked out in other worktrees, or named by another worktree's rebase or bisect
  /// (`WorktreeOperationBranches`, W2); it is kept.
  case keptBecauseInUseElsewhere(checkedOut: [String], usedByOperation: [String])
  /// The folder is gone, but a rebase or bisect state file (`path`) couldn't be read (W2b). It might
  /// name the branch, so the branch is kept.
  case keptBecauseStateUnreadable(path: String, reason: String)
}

public struct WorktreeRemovalOutcome: Equatable, Sendable {
  public let removedPath: String
  public let branch: String
  public let branchOutcome: WorktreeBranchOutcome

  /// The sheet's plain-English notice after a removal.
  public var message: String {
    let removed = "Removed \(removedPath)."
    let kept = " The branch \(branch) was kept"
    switch branchOutcome {
    case .kept: return removed + kept + "."
    case .deleted: return removed + " The branch \(branch) was deleted."
    case let .keptBecauseDeleteFailed(standardError):
      let detail = WorktreeError.detail(standardError)
      return removed + kept + ": it couldn't be deleted safely." + (detail.isEmpty ? "" : " Git said: \(detail)")
    case let .keptBecauseInUseElsewhere(checkedOut, usedByOperation):
      let causes = (checkedOut.isEmpty ? [] : ["it is checked out in " + checkedOut.joined(separator: ", ")])
        + (usedByOperation.isEmpty ? [] : ["a rebase or bisect in " + usedByOperation.joined(separator: ", ") + " still uses it"])
      return removed + kept + ": " + causes.joined(separator: ", and ") + "."
    case let .keptBecauseStateUnreadable(path, reason):
      return removed + kept + ": Corc couldn't read \(path) (\(reason)), so it can't tell whether a rebase or "
        + "bisect still uses the branch."
    }
  }
}

/// Removes an owned or lost copy the user approved (§3 S2.5). Under the same per-copy lock agents'
/// lock and unlock take:
/// 1. (timed) inspect and plan again; refuse with `.stateChanged` if anything differs from the
///    approved inspection; release a stale agent lock; take a last look at the copy's contents (L1).
/// 2. (not timed, not cancellable — M3) plain `worktree remove`, never forced. Stopping git halfway
///    would leave a half-deleted copy, so once it starts it runs to the end.
/// 3. Only when asked and allowed (`WorktreeRemovalPreview.canDeleteBranch`), and only if a fresh
///    look finds no worktree with the branch checked out, or rebasing or bisecting it: compare-and-delete
///    it at the inspected tip.
///
/// What remains unguarded (L1): the milliseconds between the last look and git's own start — a file
/// written or a commit made in exactly that window. git itself still refuses changed or untracked
/// files at that point; only an ignored file or a detached commit made in that window could be lost.
public struct WorktreeRemover: Sendable {
  /// How long step 1 may hold the copy's lock. A hung git would otherwise block the copy's agent
  /// lock and unlock (and so a Relaunch) forever.
  public static let defaultTimeout: Duration = .seconds(120)

  private let runner: any GitCommandRunning
  private let inspector: WorktreeInspector
  private let timeout: Duration

  public init(runner: any GitCommandRunning, inspector: WorktreeInspector, timeout: Duration = defaultTimeout) {
    self.runner = runner
    self.inspector = inspector
    self.timeout = timeout
  }

  /// Production entry point: the real git runner (GIT_* stripped) in the C locale.
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    let runner = GitCommandRunner(
      launchEnvironment: launchEnvironment, environmentOverrides: WorktreeCreator.gitEnvironmentOverrides)
    self.init(runner: runner, inspector: WorktreeInspector(runner: runner))
  }

  /// `recorded` and `liveAgentIDs` are read fresh by the caller for this call, not reused from the
  /// approved inspection.
  public func remove(
    _ request: WorktreeRemovalRequest, recorded: RecordedCopies, liveAgentIDs: Set<UUID>
  ) async throws -> WorktreeRemovalOutcome {
    let approved = request.approved
    return try await WorktreeLocker.copyLocks.withLock(WorktreeLocker.lockKey(for: approved.path)) {
      let preview = try await withTimeout {
        try await prepare(request, recorded: recorded, liveAgentIDs: liveAgentIDs)
      }
      return try await removeNow(
        preview, repositoryToplevel: approved.repositoryToplevel, deletesBranch: request.deletesBranch)
    }
  }

  /// Step 1: every git call here is read-only (or a stale-lock release) and cancellable.
  private func prepare(
    _ request: WorktreeRemovalRequest, recorded: RecordedCopies, liveAgentIDs: Set<UUID>
  ) async throws -> WorktreeRemovalPreview {
    let approved = request.approved
    let current = try await inspector.inspect(
      path: approved.path, repositoryToplevel: approved.repositoryToplevel, recorded: recorded,
      liveAgentIDs: liveAgentIDs)
    guard current == approved else { throw WorktreeRemovalError.stateChanged }
    let preview = try Self.approvedPreview(WorktreeCleanupPlanner.plan(current), request: request)
    let repository = URL(fileURLWithPath: approved.repositoryToplevel)
    if preview.staleLockAgent != nil {
      do {
        _ = try await runner.runCancellable(GitCommand.worktreeUnlock(path: preview.path), in: repository)
      } catch {
        throw WorktreeRemovalError.unlockFailed(standardError: WorktreeInspector.describe(error))
      }
    }
    // L1: the last look, as close to `worktree remove` as possible.
    let lastLook = try await WorktreeContentReader(runner: runner)
      .read(copy: URL(fileURLWithPath: preview.path), branch: preview.branch)
    guard lastLook.isEmpty else { throw WorktreeRemovalError.stateChanged }
    if request.deletesBranch, !lastLook.lostIfBranchDeleted.isEmpty {
      throw WorktreeRemovalError.branchDeletionWouldLoseCommits(preview.branch)
    }
    return preview
  }

  /// Runs `body` against `timeout`; at the timeout its git is stopped and `.timedOut` is thrown.
  /// Only step 1 runs here, so a timeout — even one that fires as git finishes — never hides a
  /// removal: nothing has been removed yet.
  private func withTimeout(
    _ body: @escaping @Sendable () async throws -> WorktreeRemovalPreview
  ) async throws -> WorktreeRemovalPreview {
    let timeout = self.timeout
    return try await withThrowingTaskGroup(of: WorktreeRemovalPreview?.self) { group in
      group.addTask { try await body() }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw WorktreeRemovalError.timedOut(seconds: timeout.spokenSeconds)
      }
      defer { group.cancelAll() }
      guard let first = try await group.next(), let preview = first else {
        throw WorktreeRemovalError.timedOut(seconds: timeout.spokenSeconds)
      }
      return preview
    }
  }

  /// The copy still answers for itself and nothing tracked is missing. Each step guards against an
  /// ENCLOSING repository answering instead (LOW b): the copy's own `.git` file must exist, git's
  /// toplevel from inside must be the copy itself, and its index must exist.
  private func isStillWholeCopy(_ path: String) async -> Bool {
    let copy = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: copy.appendingPathComponent(".git").path),
      let toplevel = try? await runner.run(GitCommand.showToplevel(), in: copy),
      PathIdentity.canonical(GitOutput.line(toplevel.standardOutput)) == PathIdentity.canonical(path),
      let index = try? await runner.run(GitCommand.gitPath("index"), in: copy),
      FileManager.default.fileExists(atPath: GitOutput.line(index.standardOutput)),
      let deleted = try? await runner.run(GitCommand.deletedTrackedFiles(), in: copy)
    else { return false }
    return deleted.standardOutput.isEmpty
  }

  private static func approvedPreview(
    _ plan: WorktreeCleanupPlan, request: WorktreeRemovalRequest
  ) throws -> WorktreeRemovalPreview {
    let preview: WorktreeRemovalPreview
    switch plan {
    case let .blocked(blockers):
      throw WorktreeRemovalError.blocked(blockers)
    case let .needsApproval(unmerged):
      guard request.acceptsUnmergedCommits else {
        throw WorktreeRemovalError.needsApproval(unmergedCommitCount: unmerged.unmergedCommitCount)
      }
      preview = unmerged
    case let .ready(ready):
      preview = ready
    }
    if request.deletesBranch, let reason = preview.branchKeepReason {
      throw refusal(reason, branch: preview.branch)
    }
    return preview
  }

  private static func refusal(_ reason: WorktreeBranchKeepReason, branch: String) -> WorktreeRemovalError {
    switch reason {
    case .notMerged: .branchNotMerged(branch)
    case .noSavedSession: .branchOfLostCopy(branch)
    case let .checkedOutElsewhere(paths): .branchCheckedOutElsewhere(branch: branch, paths: paths)
    case .historyLogKeepsCommits: .branchDeletionWouldLoseCommits(branch)
    }
  }

  /// Steps 2 and 3. Plain `run`: a cancelled caller can't stop git halfway.
  private func removeNow(
    _ preview: WorktreeRemovalPreview, repositoryToplevel: String, deletesBranch: Bool
  ) async throws -> WorktreeRemovalOutcome {
    let repository = URL(fileURLWithPath: repositoryToplevel)
    do {
      _ = try await runner.run(GitCommand.worktreeRemove(path: preview.path), in: repository)
    } catch {
      throw await failedRemoval(preview, repositoryToplevel: repositoryToplevel, error: error)
    }
    let outcome = { (branchOutcome: WorktreeBranchOutcome) in
      WorktreeRemovalOutcome(removedPath: preview.path, branch: preview.branch, branchOutcome: branchOutcome)
    }
    guard deletesBranch else { return outcome(.kept) }
    do {
      // Review MED: `update-ref -d` doesn't check other worktrees. Look again, from a fresh listing, right
      // before deleting; the removed copy is gone from it, so any match is another worktree. Git lists a
      // worktree mid-rebase or mid-bisect as detached, so their state files are read too (W2). Anything
      // that can't be read — git's answers or a state file (W2b) — throws, and the branch is kept.
      let listed = try WorktreeListing.parse(
        try await runner.run(GitCommand.worktreeList(), in: repository).standardOutput,
        repositoryToplevel: repositoryToplevel)
      let commonDirectory = GitOutput.line(try await runner.run(GitCommand.gitCommonDir(), in: repository).standardOutput)
      guard !commonDirectory.isEmpty else {
        throw WorktreeError.gitFailed(standardError: "git rev-parse --git-common-dir printed nothing.")
      }
      var seen = Set<String>()
      let checkedOut = WorktreeListing.folders(checkingOut: preview.branch, in: listed)
        .filter { seen.insert($0).inserted }
      let usedByOperation = try WorktreeOperationBranches.folders(
        using: preview.branch, commonDirectory: commonDirectory, repositoryToplevel: repositoryToplevel
      ).filter { seen.insert($0).inserted }
      guard checkedOut.isEmpty, usedByOperation.isEmpty else {
        return outcome(.keptBecauseInUseElsewhere(checkedOut: checkedOut, usedByOperation: usedByOperation))
      }
      _ = try await runner.run(GitCommand.deleteBranch(preview.branch, ifAt: preview.branchTip), in: repository)
      return outcome(.deleted)
    } catch let unreadable as OperationStateUnreadable {
      return outcome(.keptBecauseStateUnreadable(path: unreadable.path, reason: unreadable.reason))
    } catch {
      return outcome(.keptBecauseDeleteFailed(standardError: WorktreeInspector.describe(error)))
    }
  }

  /// `worktree remove` failed. It is partial (M3) only when git provably deleted something, or the
  /// copy can no longer be read: the folder is gone, git no longer lists it, tracked files are missing,
  /// or its git metadata can't be read. A copy still on disk, still listed, with every tracked file in
  /// place was refused up front (e.g. a new untracked file appeared after the last look) →
  /// `.removeFailed`, and nothing is marked removed.
  private func failedRemoval(
    _ preview: WorktreeRemovalPreview, repositoryToplevel: String, error: Error
  ) async -> WorktreeRemovalError {
    let standardError = WorktreeInspector.describe(error)
    let repository = URL(fileURLWithPath: repositoryToplevel)
    let exists = FileManager.default.fileExists(atPath: preview.path)
    let listed = (try? await runner.run(GitCommand.worktreeList(), in: repository)).map {
      GitWorktreeListParser.parse($0.standardOutput).contains { PathIdentity.same($0.path, preview.path) }
    }
    if exists, listed == true, await isStillWholeCopy(preview.path) {
      return .removeFailed(standardError: standardError)
    }
    return .partiallyRemoved(
      path: preview.path, branch: preview.branch, repositoryToplevel: repositoryToplevel, isFolderGone: !exists,
      standardError: standardError)
  }
}

/// So any generic error path (e.g. `localizedDescription`) shows the plain message.
extension WorktreeRemovalError: LocalizedError {
  public var errorDescription: String? { message }
}
