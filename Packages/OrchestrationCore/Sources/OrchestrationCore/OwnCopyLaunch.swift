import Foundation
import SessionPaneCore

/// Why an Own-copy launch stopped, beyond the error of the step that failed.
public enum OwnCopyLaunchError: Error, @unchecked Sendable {
  /// The saved sessions file can't be read. An Own copy is recorded there (that record is what makes
  /// the copy Corc's), so no copy is made.
  case savedSessionsUnreadable(any Error)
  /// A step failed and the copy made for the agent could not be removed safely, so it was kept (and
  /// stays recorded). `cause` is the step's own error.
  case failedLeavingCopy(path: String, cause: any Error)
}

/// The steps of launching an agent in its own copy, injected so the ORDER is tested here, not in the
/// app (which has no test target). `AgentLauncher` passes the real WorktreeCreator / WorktreeLocker /
/// descriptor store / registry calls.
public struct OwnCopyLaunchSteps: Sendable {
  /// Reads the saved sessions file; throws when it can't be used.
  public var checkSavedSessions: @Sendable () throws -> Void
  /// Makes the copy. Must call `record` with the exact copy BEFORE creating anything, and fail
  /// without creating anything when `record` throws (`WorktreeCreator.create(beforeCreating:)`).
  public var createCopy: @Sendable (_ record: @escaping @Sendable (AgentWorktree) async throws -> Void) async throws -> AgentWorktree
  /// Saves the agent's descriptor, worktree included.
  public var saveDescriptor: @Sendable (AgentWorktree) throws -> Void
  /// Removes the descriptor again (the copy never ran an agent and is gone).
  public var forgetDescriptor: @Sendable () throws -> Void
  public var lockCopy: @Sendable (AgentWorktree) async throws -> Void
  public var unlockCopy: @Sendable (AgentWorktree) async throws -> Void
  /// Removes an untouched copy; throws when it can't safely.
  public var rollBackCopy: @Sendable (AgentWorktree) async throws -> Void
  /// Starts the agent in `worktree.launchDirectory`; returns its pane id.
  public var spawn: @Sendable (AgentWorktree) async throws -> UUID
  /// Whether a failed `createCopy` left something of ours behind (then the record is kept).
  public var createLeftCopyBehind: @Sendable (Error) -> Bool

  public init(
    checkSavedSessions: @escaping @Sendable () throws -> Void,
    createCopy: @escaping @Sendable (_ record: @escaping @Sendable (AgentWorktree) async throws -> Void) async throws -> AgentWorktree,
    saveDescriptor: @escaping @Sendable (AgentWorktree) throws -> Void,
    forgetDescriptor: @escaping @Sendable () throws -> Void,
    lockCopy: @escaping @Sendable (AgentWorktree) async throws -> Void,
    unlockCopy: @escaping @Sendable (AgentWorktree) async throws -> Void,
    rollBackCopy: @escaping @Sendable (AgentWorktree) async throws -> Void,
    spawn: @escaping @Sendable (AgentWorktree) async throws -> UUID,
    createLeftCopyBehind: @escaping @Sendable (Error) -> Bool
  ) {
    self.checkSavedSessions = checkSavedSessions
    self.createCopy = createCopy
    self.saveDescriptor = saveDescriptor
    self.forgetDescriptor = forgetDescriptor
    self.lockCopy = lockCopy
    self.unlockCopy = unlockCopy
    self.rollBackCopy = rollBackCopy
    self.spawn = spawn
    self.createLeftCopyBehind = createLeftCopyBehind
  }
}

/// Plan §3b S1 + §3c R1 ordering: check the saved sessions file → record the copy → create it →
/// lock it for the agent → spawn. The record exists before the copy does, so a crash at any point
/// never leaves a copy Corc doesn't know it made. On failure everything is undone in reverse —
/// unlock, roll back, forget the record — and a copy that can't be rolled back is KEPT, and so is its
/// record. Rollback only ever runs before the agent started.
public enum OwnCopyLaunch {
  public static func run(_ steps: OwnCopyLaunchSteps) async throws -> (id: UUID, worktree: AgentWorktree) {
    do {
      try steps.checkSavedSessions()
    } catch {
      throw OwnCopyLaunchError.savedSessionsUnreadable(error)
    }

    let worktree: AgentWorktree
    do {
      worktree = try await steps.createCopy { try steps.saveDescriptor($0) }
    } catch {
      if !steps.createLeftCopyBehind(error) { try? steps.forgetDescriptor() }
      throw error
    }

    do {
      try await steps.lockCopy(worktree)
    } catch {
      throw await undo(worktree, after: error, locked: false, steps)
    }
    do {
      return (try await steps.spawn(worktree), worktree)
    } catch {
      throw await undo(worktree, after: error, locked: true, steps)
    }
  }

  private static func undo(
    _ worktree: AgentWorktree, after cause: Error, locked: Bool, _ steps: OwnCopyLaunchSteps
  ) async -> Error {
    if locked { try? await steps.unlockCopy(worktree) }
    do {
      try await steps.rollBackCopy(worktree)
    } catch {
      return OwnCopyLaunchError.failedLeavingCopy(path: worktree.path, cause: cause)
    }
    try? steps.forgetDescriptor()
    return cause
  }
}
