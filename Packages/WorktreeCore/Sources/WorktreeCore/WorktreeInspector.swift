import Foundation
import CommandOSShell
import GitPanelCore

/// One row of the Worktrees list: a worktree git lists, with its inspection — or why it couldn't be
/// inspected (a row that can't be read is shown, never dropped).
public struct WorktreeInventoryRow: Equatable, Sendable {
  public let listing: GitWorktree
  public let inspection: WorktreeInspection?
  public let failure: String?
  /// Whose copy it is, and whether its folder is on disk: the inspection's answers, or for a row that
  /// couldn't be inspected the same reads without it — so every row is sorted by `ProjectCopyRule` (W1).
  public let ownership: WorktreeOwnership
  public let exists: Bool

  init(listing: GitWorktree, inspection: WorktreeInspection) {
    self.listing = listing
    self.inspection = inspection
    self.failure = nil
    self.ownership = inspection.ownership
    self.exists = inspection.exists
  }

  init(listing: GitWorktree, failure: String, ownership: WorktreeOwnership, exists: Bool) {
    self.listing = listing
    self.inspection = nil
    self.failure = failure
    self.ownership = ownership
    self.exists = exists
  }

  /// The row's "No saved session" badge: a lost copy, inspected or not (review L5a — a lost copy that
  /// couldn't be inspected is still listed with this project's copies and must say why).
  public var hasNoSavedSession: Bool { ownership == .notRecorded }
}

/// Every worktree of one repository, main worktree first.
public struct WorktreeInventory: Equatable, Sendable {
  public let repositoryToplevel: String
  public let rows: [WorktreeInventoryRow]
}

/// Reads the facts cleanup decides from (§3 S2.3, §3b B1/B2/S4): ownership, what `worktree remove`
/// would lose (changes, untracked AND gitignored files), HEAD vs the recorded branch, operations in
/// progress, locks, processes working inside, and whether the branch is merged into its base.
/// Read-only: it never changes the repository or the disk.
public struct WorktreeInspector: Sendable {
  private static let branchRefPrefix = "refs/heads/"
  private static let shortCommitLength = 8
  /// State files in a worktree's own git directory, per operation.
  private static let operationMarkers: [(file: String, operation: WorktreeOperation)] = [
    ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
    ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert), ("sequencer", .cherryPick),
    ("BISECT_START", .bisect), ("BISECT_LOG", .bisect),
  ]

  private let runner: any GitCommandRunning
  private let processScanner: any WorktreeProcessScanning

  public init(runner: any GitCommandRunning, processScanner: any WorktreeProcessScanning = LiveWorktreeProcessScanner()) {
    self.runner = runner
    self.processScanner = processScanner
  }

  /// Production entry point: the real git runner (GIT_* stripped) in the C locale.
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    self.init(
      runner: GitCommandRunner(
        launchEnvironment: launchEnvironment, environmentOverrides: WorktreeCreator.gitEnvironmentOverrides))
  }

  /// The main worktree of the repository `projectFolder` is in (the project may itself be a
  /// subfolder, or a linked worktree).
  public func repositoryToplevel(of projectFolder: URL) async throws -> String {
    let commonDir = try await text(GitCommand.gitCommonDir(), in: projectFolder)
    guard (commonDir as NSString).lastPathComponent == ".git" else {
      let kind = await UnsupportedRepositoryKind.of(projectFolder) { arguments, folder in
        try? await text(arguments, in: folder)
      }
      throw WorktreeError.unsupportedRepository(kind)
    }
    return PathIdentity.canonical((commonDir as NSString).deletingLastPathComponent)
  }

  /// Every worktree of the project's repository as git lists it, read no further (two git calls).
  public func listing(projectFolder: URL) async throws -> (repositoryToplevel: String, worktrees: [GitWorktree]) {
    let toplevel = try await repositoryToplevel(of: projectFolder)
    return (toplevel, try await list(repositoryToplevel: toplevel))
  }

  /// Every worktree of the project's repository. Only owned and lost copies are read deeply.
  public func inventory(
    projectFolder: URL, recorded: RecordedCopies, liveAgentIDs: Set<UUID>
  ) async throws -> WorktreeInventory {
    let toplevel = try await repositoryToplevel(of: projectFolder)
    let listed = try await list(repositoryToplevel: toplevel)
    var rows: [WorktreeInventoryRow] = []
    for entry in listed {
      do {
        let inspection = try await inspect(
          entry: entry, path: entry.path, listed: listed, repositoryToplevel: toplevel, recorded: recorded,
          liveAgentIDs: liveAgentIDs)
        rows.append(WorktreeInventoryRow(listing: entry, inspection: inspection))
      } catch {
        rows.append(
          WorktreeInventoryRow(
            listing: entry, failure: Self.describe(error),
            ownership: WorktreeOwnership.of(worktreePath: entry.path, repositoryToplevel: toplevel, recorded: recorded),
            exists: FileManager.default.fileExists(atPath: entry.path)))
      }
    }
    return WorktreeInventory(repositoryToplevel: toplevel, rows: rows)
  }

  /// One worktree, freshly listed and read.
  public func inspect(
    path: String, repositoryToplevel: String, recorded: RecordedCopies, liveAgentIDs: Set<UUID>
  ) async throws -> WorktreeInspection {
    let listed = try await list(repositoryToplevel: repositoryToplevel)
    let entry = listed.first { PathIdentity.same($0.path, path) }
    return try await inspect(
      entry: entry, path: path, listed: listed, repositoryToplevel: repositoryToplevel, recorded: recorded,
      liveAgentIDs: liveAgentIDs)
  }

  private func inspect(
    entry: GitWorktree?, path: String, listed: [GitWorktree], repositoryToplevel: String, recorded: RecordedCopies,
    liveAgentIDs: Set<UUID>
  ) async throws -> WorktreeInspection {
    let canonical = PathIdentity.canonical(path)
    let ownership = WorktreeOwnership.of(
      worktreePath: canonical, repositoryToplevel: repositoryToplevel, recorded: recorded)
    let exists = FileManager.default.fileExists(atPath: canonical)
    let isPrunable = entry?.isPrunable ?? false
    let isReadable = ownership.isCleanupCandidate && entry != nil && exists && !isPrunable
    let repository = URL(fileURLWithPath: repositoryToplevel)
    let worktree = URL(fileURLWithPath: canonical)
    let keptBranch = ownership.keptBranch(checkedOut: entry?.branch, isDetached: entry?.isDetached ?? false)

    let identity = Self.identity(of: path, entry: entry, listed: listed, record: ownership.record)
    var contents = WorktreeContents.empty
    var operations: [WorktreeOperation] = []
    var processIDs: [Int32] = []
    if isReadable, identity.isSafe {
      contents = try await WorktreeContentReader(runner: runner).read(copy: worktree, branch: keptBranch)
      operations = try await operationsInProgress(in: worktree)
    }
    if ownership.isCleanupCandidate, exists {
      processIDs = try processScanner.processes(workingInside: canonical)
    }
    var branchTip: String?
    var merge: WorktreeMergeState?
    let elsewhere = listed.filter { !PathIdentity.same($0.path, path) }
    let branchCheckedOutElsewhere = keptBranch.map { WorktreeListing.folders(checkingOut: $0, in: elsewhere) } ?? []
    if let keptBranch {
      branchTip = try await commit(Self.branchRefPrefix + keptBranch, in: repository)
      if let branchTip {
        let main = listed.first
        merge = try await mergeState(
          tip: branchTip, baseBranch: ownership.record?.baseBranch ?? main?.branch,
          fallbackCommit: ownership.record?.baseCommit ?? main?.head, in: repository)
      }
    }
    return WorktreeInspection(
      path: canonical, repositoryToplevel: repositoryToplevel, ownership: ownership, isListed: entry != nil,
      exists: exists, isPrunable: isPrunable, head: entry?.head, branch: entry?.branch,
      isDetached: entry?.isDetached ?? false, lock: Self.lockState(entry, recordedAgents: ownership.record?.agentIDs ?? [], liveAgentIDs: liveAgentIDs),
      identity: identity, contents: contents, operations: operations, processIDs: processIDs,
      runningAgents: ownership.record?.agentIDs.filter(liveAgentIDs.contains) ?? [], branchTip: branchTip,
      merge: merge, branchCheckedOutElsewhere: branchCheckedOutElsewhere)
  }

  /// M1: the folder cleanup would act on must be exactly the recorded one. A symlink at the recorded
  /// or listed path, or a record whose path no longer resolves to itself, could point every check —
  /// and `worktree remove` — at a DIFFERENT worktree.
  private static func identity(
    of path: String, entry: GitWorktree?, listed: [GitWorktree], record: RecordedCopy?
  ) -> WorktreeIdentity {
    let candidates = [path, entry?.path, record?.path].compactMap { $0 }
    let symlinks = Array(Set(candidates.filter(isSymlink))).sorted()
    let matches = listed.filter { PathIdentity.same($0.path, path) }.count
    let isExact = record.map { PathIdentity.canonical($0.path) == $0.path } ?? true
    return WorktreeIdentity(symlinks: symlinks, matchingListings: matches, isRecordedPathExact: isExact)
  }

  /// lstat: true when `path` itself is a symbolic link (not when a parent folder is).
  static func isSymlink(_ path: String) -> Bool {
    let type = (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    return type == .typeSymbolicLink
  }

  // MARK: - Facts

  private func list(repositoryToplevel: String) async throws -> [GitWorktree] {
    try WorktreeListing.parse(
      try await data(GitCommand.worktreeList(), in: URL(fileURLWithPath: repositoryToplevel)),
      repositoryToplevel: repositoryToplevel)
  }

  /// A Corc agent lock counts as this copy's only when a saved session of this copy is that
  /// agent; any other agent (e.g. from another Corc instance) is someone else's lock.
  private static func lockState(
    _ entry: GitWorktree?, recordedAgents: [UUID], liveAgentIDs: Set<UUID>
  ) -> WorktreeLockState {
    guard let entry, entry.isLocked else { return .unlocked }
    guard let agent = WorktreeLocker.agentID(fromReason: entry.lockReason), recordedAgents.contains(agent) else {
      return .other(reason: entry.lockReason)
    }
    return .agent(agent, isRunning: liveAgentIDs.contains(agent))
  }

  private func operationsInProgress(in worktree: URL) async throws -> [WorktreeOperation] {
    let gitDir = try await text(GitCommand.gitDir(), in: worktree)
    let found = Self.operationMarkers
      .filter { FileManager.default.fileExists(atPath: (gitDir as NSString).appendingPathComponent($0.file)) }
      .map(\.operation)
    return WorktreeOperation.allCases.filter(found.contains)
  }

  /// O3: "merged" = the tip is an ancestor of the recorded base branch — or, with no recorded base,
  /// of the main folder's current branch. A base branch that no longer exists (or no branch at all)
  /// falls back to the commit the copy was made from: merged then means "no new commits". A lost copy
  /// has no record: its base is the main folder's branch, or with none, the main folder's commit.
  private func mergeState(
    tip: String, baseBranch: String?, fallbackCommit: String?, in repository: URL
  ) async throws -> WorktreeMergeState {
    let (base, baseLabel, baseCommit) = try await mergeBase(
      branch: baseBranch, fallbackCommit: fallbackCommit, in: repository)
    let isMerged = try await isAncestor(tip, of: baseCommit, in: repository)
    let countText = try await text(GitCommand.commitCount(from: baseCommit, to: tip), in: repository)
    guard let count = Int(countText) else {
      throw WorktreeError.gitFailed(standardError: "git rev-list --count printed \(countText).")
    }
    return WorktreeMergeState(
      base: base, baseLabel: baseLabel, baseCommit: baseCommit, isMerged: isMerged, unmergedCommitCount: count)
  }

  /// `branch` when it still resolves, else `fallbackCommit`: (ref, short label, commit).
  private func mergeBase(
    branch: String?, fallbackCommit: String?, in repository: URL
  ) async throws -> (String, String, String) {
    if let branch, let resolved = try await commit(Self.branchRefPrefix + branch, in: repository) {
      return (Self.branchRefPrefix + branch, branch, resolved)
    }
    guard let fallbackCommit else {
      throw WorktreeError.gitFailed(standardError: "There is no branch or commit to compare the copy's branch with.")
    }
    return (fallbackCommit, String(fallbackCommit.prefix(Self.shortCommitLength)), fallbackCommit)
  }

  private func isAncestor(_ ancestor: String, of descendant: String, in repository: URL) async throws -> Bool {
    do {
      _ = try await runner.runCancellable(GitCommand.isAncestor(ancestor, of: descendant), in: repository)
      return true
    } catch let failure as GitProcessFailure where failure.exitStatus == 1 {
      return false
    } catch {
      throw WorktreeError.gitFailed(standardError: Self.describe(error))
    }
  }

  /// The commit `revision` names, or nil when it names none (e.g. a deleted branch).
  private func commit(_ revision: String, in directory: URL) async throws -> String? {
    do {
      let sha = String(decoding: try await runner.runCancellable(GitCommand.verifyCommit(revision), in: directory).standardOutput, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return sha.isEmpty ? nil : sha
    } catch let failure as GitProcessFailure where failure.exitStatus == 1 {
      return nil
    } catch {
      throw WorktreeError.gitFailed(standardError: Self.describe(error))
    }
  }

  private func text(_ arguments: [String], in directory: URL) async throws -> String {
    GitOutput.line(try await data(arguments, in: directory))
  }

  private func data(_ arguments: [String], in directory: URL) async throws -> Data {
    try await result(arguments, in: directory).standardOutput
  }

  /// Every inspector git call is read-only, so it is cancellable: a removal that times out stops it.
  private func result(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    do {
      return try await runner.runCancellable(arguments, in: directory)
    } catch let cancelled as CancellationError {
      throw cancelled
    } catch {
      throw WorktreeError.gitFailed(standardError: Self.describe(error))
    }
  }

  static func describe(_ error: Error) -> String {
    if let failure = error as? GitProcessFailure { return failure.standardError }
    if let worktreeError = error as? WorktreeError { return worktreeError.message }
    if error is WorktreeProcessScanFailed { return "Couldn't read the list of running processes." }
    return error.localizedDescription
  }
}

extension WorktreeInventory {
  /// O4: this project's copies (`ProjectCopyRule` — the same rows "Worktrees (N)" counts, W1), the only
  /// rows that can be removed, and every other worktree of the repository, shown read-only. The main
  /// worktree is in neither.
  public func sections(
    projectAgentIDs: Set<UUID>, projectFolders: [String]
  ) -> (mine: [WorktreeInventoryRow], others: [WorktreeInventoryRow]) {
    var mine: [WorktreeInventoryRow] = []
    var others: [WorktreeInventoryRow] = []
    for row in rows where !PathIdentity.same(row.listing.path, repositoryToplevel) {
      let isProjectCopy = ProjectCopyRule.isProjectCopy(
        path: row.listing.path, isPrunable: row.listing.isPrunable, exists: row.exists, ownership: row.ownership,
        repositoryToplevel: repositoryToplevel, projectAgentIDs: projectAgentIDs, projectFolders: projectFolders)
      if isProjectCopy {
        mine.append(row)
      } else {
        others.append(row)
      }
    }
    return (mine, others)
  }

  /// `copyPath` is one of `projectFolders` or holds one: removing the copy would delete that project.
  public static func isProjectInside(_ copyPath: String, projectFolders: [String]) -> Bool {
    projectFolders.contains { PathIdentity.contains(copyPath, $0) }
  }
}
