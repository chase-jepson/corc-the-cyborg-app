import Foundation

/// Debounces external-change signals (FSEvents callbacks, scene-activation, panel-appear) into a
/// single deferred refresh. Mirrors `FileWorkspaceCore`'s `HighlightScheduler` /
/// `ProjectSearchScheduler` pattern: `signalChange` cancels any still-pending refresh, waits
/// `debounceInterval`, then calls `onRefresh` on `MainActor` — so a burst of git-directory writes
/// (a commit touches `.git/index`, `HEAD`, a ref file, and the worktree in one breath) collapses into
/// ONE `git status` call instead of one per FSEvents callback.
public actor GitAutoRefreshCoalescer {
  private let debounceInterval: Duration
  private var pendingTask: Task<Void, Never>?

  public init(debounceInterval: Duration = .milliseconds(400)) {
    self.debounceInterval = debounceInterval
  }

  public func signalChange(onRefresh: @escaping @MainActor @Sendable () async -> Void) {
    pendingTask?.cancel()
    let interval = debounceInterval
    pendingTask = Task {
      try? await Task.sleep(for: interval)
      guard !Task.isCancelled else { return }
      await onRefresh()
    }
  }
}
