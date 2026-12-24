import Foundation

/// An async mutual-exclusion lock per string key (FIFO waiters). `WorktreeCreator` holds it per
/// repository from name choice through `worktree add`, so two creates in this process never race
/// for the same `cos/<leaf>` — the second one sees the first one's branch and picks `-2`.
/// Cross-process races are still safe: branch creation is create-only, so the loser just fails.
actor KeyedAsyncLock {
  private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  /// `onWait` runs (on this actor) only when another holder has the key, right before queueing.
  func withLock<T: Sendable>(
    _ key: String, onWait: (@Sendable () -> Void)? = nil, _ body: @Sendable () async throws -> T
  ) async throws -> T {
    await acquire(key, onWait: onWait)
    do {
      let result = try await body()
      release(key)
      return result
    } catch {
      release(key)
      throw error
    }
  }

  /// A key present in `waiters` is held; its array is the queue behind the holder.
  private func acquire(_ key: String, onWait: (@Sendable () -> Void)?) async {
    guard waiters[key] != nil else {
      waiters[key] = []
      return
    }
    onWait?()
    await withCheckedContinuation { waiters[key, default: []].append($0) }
  }

  private func release(_ key: String) {
    guard var queue = waiters[key], !queue.isEmpty else {
      waiters[key] = nil
      return
    }
    let next = queue.removeFirst()
    waiters[key] = queue
    next.resume()
  }
}
