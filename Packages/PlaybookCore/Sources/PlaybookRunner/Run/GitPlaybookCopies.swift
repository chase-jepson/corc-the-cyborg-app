import CommandOSShell
import Foundation
import GitPanelCore
import WorktreeCore

/// What the launch sweep does to a run's copy after a crash: unlock it, check it, remove it.
public protocol PlaybookCopyHandling: Sendable {
  func unlock(_ copy: CreatedWorktree, owner: UUID) async throws
  func rollBack(_ copy: CreatedWorktree) async throws
  func inspect(_ copy: CreatedWorktree) async throws -> CopySnapshot
  /// Whether `git worktree list` names the copy's folder. Throws when the listing can't be trusted.
  func isListed(_ copy: CreatedWorktree) async throws -> Bool
  /// Deletes the copy's branch only if no worktree has it checked out and it still points at the
  /// copy's base (a crash after the branch was made, before `git worktree add`).
  func deleteLeftoverBranch(_ copy: CreatedWorktree) async throws
}

/// A run's own copy through WorktreeCore and real git (GIT_* stripped, C locale): made with
/// `WorktreeCreator` as `playbook-<id>` (§3.3 step 5), locked with `WorktreeLocker` under the run's
/// owner UUID, removed only when untouched.
public struct GitPlaybookCopies: PlaybookCopyHandling {
  public let git: any GitCommandRunning

  public init(git: any GitCommandRunning) {
    self.git = git
  }

  /// Production: the real git runner on the login environment.
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    self.init(
      git: GitCommandRunner(
        launchEnvironment: launchEnvironment, environmentOverrides: WorktreeCreator.gitEnvironmentOverrides))
  }

  public func create(
    playbookID: String, project: URL, date: Date, reserved: [ReservedCopy],
    beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void
  ) async throws -> CreatedWorktree {
    let request = WorktreeRequest(
      projectFolder: project, taskName: PlaybookCopyName.taskName(forPlaybookID: playbookID), provider: "claude",
      date: date, reserved: reserved, isPlaybookCopy: true)
    return try await WorktreeCreator(runner: git).create(request, beforeCreating: beforeCreating)
  }

  /// A failed create that may have left our branch or folder behind (the same rule an Own-copy
  /// launch keeps its record by).
  public static func createLeftCopyBehind(_ error: Error) -> Bool {
    switch error as? WorktreeError {
    case .createLeftovers?, .rollbackFailed?: true
    case .createBlockedByExistingFolder(_, let leftoverBranch, _)?: leftoverBranch != nil
    default: false
    }
  }

  public func lock(_ copy: CreatedWorktree, owner: UUID) async throws {
    try await WorktreeLocker(runner: git).lock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: owner)
  }

  public func unlock(_ copy: CreatedWorktree, owner: UUID) async throws {
    try await WorktreeLocker(runner: git).unlock(path: copy.path, repositoryToplevel: copy.repositoryToplevel, agentID: owner)
  }

  public func rollBack(_ copy: CreatedWorktree) async throws {
    try await WorktreeCreator(runner: git).rollback(copy)
  }

  public func inspect(_ copy: CreatedWorktree) async throws -> CopySnapshot {
    try await CopyFence.inspect(copy, git: git)
  }

  public func isListed(_ copy: CreatedWorktree) async throws -> Bool {
    try await listedWorktrees(of: copy).contains { PathIdentity.same($0.path, copy.path) }
  }

  public func deleteLeftoverBranch(_ copy: CreatedWorktree) async throws {
    guard try await !listedWorktrees(of: copy).contains(where: { $0.branch == copy.branch }) else { return }
    _ = try await git.run(
      GitCommand.deleteBranch(copy.branch, ifAt: copy.baseCommit), in: URL(fileURLWithPath: copy.repositoryToplevel))
  }

  /// `git worktree list`, trusted only when it names the main worktree first (a cut-off listing
  /// would read as "not listed").
  private func listedWorktrees(of copy: CreatedWorktree) async throws -> [GitWorktree] {
    let output = try await git.run(GitCommand.worktreeList(), in: URL(fileURLWithPath: copy.repositoryToplevel))
    let listed = GitWorktreeListParser.parse(output.standardOutput)
    guard let main = listed.first, PathIdentity.same(main.path, copy.repositoryToplevel) else {
      throw WorktreeError.gitFailed(standardError: "git worktree list didn't list the main worktree.")
    }
    return listed
  }
}
