import Foundation
import CommandOSShell
import GitPanelCore

/// Keeps an agent's worktree from being removed, pruned, or moved while the agent runs (§3c R1):
/// `git worktree lock` with a reason naming the agent. `WorktreeCreator.rollback` refuses a locked
/// worktree, so a copy a live agent is using can never be rolled back under it. Every unlock checks
/// the reason first — only the lock this agent took is ever released.
///
/// Check-then-act is only safe one at a time: every lock and unlock of one copy, from any locker in
/// this process, runs under one per-copy lock. Otherwise an unlock that has already read "locked for
/// A" could run after a relaunch released A and locked for B — and remove B's lock.
public struct WorktreeLocker: Sendable {
  private static let reasonPrefix = "CommandOS agent "
  /// Shared with `WorktreeRemover`, so a removal and an agent's lock or unlock of the same copy never
  /// interleave.
  static let copyLocks = KeyedAsyncLock()

  /// How long one lock or unlock may take. A relaunch holds its conversation's reservation across
  /// both, so a hung git (e.g. a stuck credential or fsmonitor) must not hold it forever.
  public static let defaultTimeout: Duration = .seconds(30)

  private let runner: any GitCommandRunning
  private let timeout: Duration

  public init(runner: any GitCommandRunning, timeout: Duration = defaultTimeout) {
    self.runner = runner
    self.timeout = timeout
  }

  /// Production entry point: the real git runner (GIT_* stripped) in the C locale.
  public init(launchEnvironment: ProcessLaunchEnvironment) {
    self.init(
      runner: GitCommandRunner(
        launchEnvironment: launchEnvironment, environmentOverrides: WorktreeCreator.gitEnvironmentOverrides))
  }

  public static func reason(agentID: UUID) -> String {
    reasonPrefix + agentID.uuidString.lowercased()
  }

  /// The agent a lock reason names, when it is exactly a reason `reason(agentID:)` wrote.
  public static func agentID(fromReason reason: String?) -> UUID? {
    guard let reason, reason.hasPrefix(reasonPrefix) else { return nil }
    let id = String(reason.dropFirst(reasonPrefix.count))
    guard let uuid = UUID(uuidString: id), reason == Self.reason(agentID: uuid) else { return nil }
    return uuid
  }

  /// Locks `path` for `agentID`. Already locked by this same agent → done (a retry is harmless).
  /// Locked by anyone else, or any other failure → `.lockFailed`.
  public func lock(path: String, repositoryToplevel: String, agentID: UUID) async throws {
    try await Self.copyLocks.withLock(Self.lockKey(for: path)) {
      try await withTimeout(onTimeout: { WorktreeError.lockFailed(path: path, standardError: $0) }) {
        try await lockNow(path: path, repositoryToplevel: repositoryToplevel, agentID: agentID)
      }
    }
  }

  private func lockNow(path: String, repositoryToplevel: String, agentID: UUID) async throws {
    let reason = Self.reason(agentID: agentID)
    let repository = URL(fileURLWithPath: repositoryToplevel)
    do {
      _ = try await runner.runCancellable(GitCommand.worktreeLock(path: path, reason: reason), in: repository)
    } catch {
      let entry = try? await listed(path, in: repository)
      if let entry, entry.isLocked {
        if entry.lockReason == reason { return }
        throw WorktreeError.alreadyLocked(path: path, reason: entry.lockReason)
      }
      throw WorktreeError.lockFailed(path: path, standardError: (error as? GitProcessFailure)?.standardError ?? "")
    }
  }

  /// Unlocks `path` only if it is locked for `agentID`. Not locked, locked by someone else, or no
  /// longer listed → nothing to do. A git failure → `.unlockFailed`.
  public func unlock(path: String, repositoryToplevel: String, agentID: UUID) async throws {
    try await Self.copyLocks.withLock(Self.lockKey(for: path)) {
      try await withTimeout(onTimeout: { _ in WorktreeError.unlockFailed(path: path) }) {
        try await unlockNow(path: path, repositoryToplevel: repositoryToplevel, agentID: agentID)
      }
    }
  }

  /// Where a hand-over left the copy's lock.
  public enum HandOverResult: Equatable, Sendable {
    /// Locked for `next`: the lock followed the agent.
    case lockedForNext
    /// Still locked for `previous`: its unlock failed.
    case lockedForPrevious
    /// Not locked: `previous`'s lock was released, and the lock for `next` failed twice.
    case unlocked
    /// git couldn't even say.
    case unknown
  }

  /// Moves `path`'s lock from `previous` to `next` under one hold of the copy's lock, so no removal can
  /// slip in between: a rotation's successor takes over the copy its predecessor ran in, and the lock
  /// follows the AGENT (core-three I1c #4). Locked for `previous` → unlocked, then locked for `next`;
  /// already locked for `next`, or not locked → locked for `next`. Locked by anyone else →
  /// `.alreadyLocked`, and nothing changes.
  ///
  /// When the first try fails — git errors, or hangs past the timeout — the lock for `next` is tried once
  /// more with a fresh bound, outside the timed-out (cancelled) try and still under the copy's lock
  /// (review-i1c N-A). Returns where the lock ended up, so the caller can say it truly.
  @discardableResult
  public func handOver(
    path: String, repositoryToplevel: String, from previous: UUID, to next: UUID
  ) async throws -> HandOverResult {
    try await Self.copyLocks.withLock(Self.lockKey(for: path)) {
      do {
        try await withTimeout(onTimeout: { WorktreeError.lockFailed(path: path, standardError: $0) }) {
          // Unlocks only a lock `previous` holds; anyone else's makes the lock below fail.
          try await unlockNow(path: path, repositoryToplevel: repositoryToplevel, agentID: previous)
          try await lockNow(path: path, repositoryToplevel: repositoryToplevel, agentID: next)
        }
        return .lockedForNext
      } catch let error as WorktreeError {
        if case .alreadyLocked(_, let reason) = error, reason != Self.reason(agentID: previous) { throw error }
        do {
          try await withTimeout(onTimeout: { WorktreeError.lockFailed(path: path, standardError: $0) }) {
            try await lockNow(path: path, repositoryToplevel: repositoryToplevel, agentID: next)
          }
          return .lockedForNext
        } catch {
          // The retry failed too; the real lock state decides what the caller is told.
        }
        return await lockState(path, repositoryToplevel: repositoryToplevel, previous: previous, next: next)
      }
    }
  }

  /// Where the copy's lock is now, read with a fresh bound.
  private func lockState(_ path: String, repositoryToplevel: String, previous: UUID, next: UUID) async -> HandOverResult {
    let entry: GitWorktree?
    do {
      entry = try await withTimeout(onTimeout: { WorktreeError.lockFailed(path: path, standardError: $0) }) {
        try await listed(path, in: URL(fileURLWithPath: repositoryToplevel))
      }
    } catch {
      return .unknown
    }
    guard let listed = entry else { return .unknown }
    guard listed.isLocked else { return .unlocked }
    switch listed.lockReason {
    case Self.reason(agentID: next): return .lockedForNext
    case Self.reason(agentID: previous): return .lockedForPrevious
    default: return .unknown
    }
  }

  private func unlockNow(path: String, repositoryToplevel: String, agentID: UUID) async throws {
    let repository = URL(fileURLWithPath: repositoryToplevel)
    do {
      guard let entry = try await listed(path, in: repository), entry.isLocked,
        entry.lockReason == Self.reason(agentID: agentID)
      else { return }
      _ = try await runner.runCancellable(GitCommand.worktreeUnlock(path: path), in: repository)
    } catch {
      throw WorktreeError.unlockFailed(path: path)
    }
  }

  /// Runs `body` (whose git calls are cancellable) against `timeout`; at the timeout the git call is
  /// stopped and `onTimeout(detail)` is thrown.
  @discardableResult
  private func withTimeout<Value: Sendable>(
    onTimeout: @escaping @Sendable (String) -> WorktreeError, _ body: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let timeout = self.timeout
    return try await withThrowingTaskGroup(of: Value.self) { group in
      group.addTask { try await body() }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw onTimeout("git didn't answer within \(timeout.spokenSeconds), so Corc stopped it.")
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw onTimeout("") }
      return first
    }
  }

  /// One key per copy on disk: canonical path, case-folded on a case-insensitive volume.
  static func lockKey(for path: String) -> String {
    let canonical = PathIdentity.canonical(path)
    return PathIdentity.isCaseInsensitiveVolume(at: canonical) ? canonical.lowercased() : canonical
  }

  private func listed(_ path: String, in repository: URL) async throws -> GitWorktree? {
    let data = try await runner.runCancellable(GitCommand.worktreeList(), in: repository).standardOutput
    return try WorktreeListing.parse(data, repositoryToplevel: repository.path).first { PathIdentity.same($0.path, path) }
  }
}
