import Foundation

/// Debounces + backgrounds find-in-project search — mirrors `HighlightScheduler`'s pattern for the
/// same reason: `ProjectSearchEngine.search` walks the whole project's files on disk, so it must never
/// run synchronously on every keystroke. `scheduleSearch` cancels any still-pending request, waits
/// `debounceInterval`, then searches on THIS actor's own executor and delivers results on `MainActor`
/// via `onResult`.
public actor ProjectSearchScheduler {
  private let debounceInterval: Duration
  private var pendingTask: Task<Void, Never>?

  public init(debounceInterval: Duration = .milliseconds(200)) {
    self.debounceInterval = debounceInterval
  }

  public func scheduleSearch(
    for query: String, in root: URL, ignoreRules: IgnoreRules = .default, caseSensitive: Bool,
    onResult: @escaping @MainActor @Sendable ([ProjectSearchMatch]) -> Void
  ) {
    pendingTask?.cancel()
    let interval = debounceInterval
    pendingTask = Task {
      try? await Task.sleep(for: interval)
      guard !Task.isCancelled else { return }
      let results = ProjectSearchEngine.search(
        query, in: root, ignoreRules: ignoreRules, caseSensitive: caseSensitive)
      guard !Task.isCancelled else { return }
      await onResult(results)
    }
  }
}
