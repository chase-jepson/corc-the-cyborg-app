import AgentStateCore
import Foundation
import OSLog
import OrchestrationCore
import SessionPaneCore
import WorktreeCore

// The Own copy's lock while its agent runs (§3c R1; moved from AgentLauncher.swift, review-i1c).
extension AgentLauncher {
  func lock(_ worktree: AgentWorktree, for agentID: UUID) async throws {
    try await worktreeLocker.lock(
      path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, agentID: agentID)
  }

  func unlock(_ worktree: AgentWorktree, for agentID: UUID) async throws {
    try await worktreeLocker.unlock(
      path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, agentID: agentID)
  }

  /// Releases the copy's lock once the agent has exited. A pane closed from the grid leaves the
  /// registry first; `close` unlocks that one after its process is gone, so this just stops.
  func scheduleExitCheck(_ id: UUID, worktree: AgentWorktree) {
    exitCheckQueue.asyncAfter(deadline: .now() + Self.exitCheckInterval) { [weak self] in
      guard let self, let pane = registry.pane(id) else { return }
      guard pane.activity.snapshot().exit != nil else {
        scheduleExitCheck(id, worktree: worktree)
        return
      }
      unlockAfterExit(worktree, for: id, agent: agentOfPane(id))
    }
  }

  /// After agent pane `id` exited, its copy's lock follows its agent (I1c #4, review-i1c N-A): to a live
  /// pane of the same agent in that copy — its rotation successor — else it is released, and only when
  /// it still names `id`. Decided when the task runs, and a successor that exits while the lock moves to
  /// it gets its own exit's rule (`OwnCopyLockOnExit.carryOut`, I1c residual LOW). `mayRelease` false: the pane's CLI may still run (held for a `git`, lane-mark15 item 1), so
  /// the lock only moves to a live heir, never goes.
  func unlockAfterExit(_ worktree: AgentWorktree, for id: UUID, agent: AgentID?, mayRelease: Bool = true) {
    let steps = OwnCopyLockOnExit.Steps(
      livePanes: { [weak self] in self?.liveCopyPanes ?? [] },
      release: { [worktreeLocker] pane in
        try await worktreeLocker.unlock(path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, agentID: pane)
      },
      handOver: { [worktreeLocker] from, to in
        let result = try await worktreeLocker.handOver(
          path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, from: from, to: to)
        return result == .lockedForNext ? .moved : .notMoved("\(result)")
      },
      log: { AgentLauncher.rotationLog.error("\($0, privacy: .private)") })
    Task { await OwnCopyLockOnExit.carryOut(exitedPane: id, agent: agent, copyPath: worktree.path, steps: steps, mayRelease: mayRelease) }
  }
}
