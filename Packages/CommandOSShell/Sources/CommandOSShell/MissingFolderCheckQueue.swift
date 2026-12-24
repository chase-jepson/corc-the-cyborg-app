import Foundation

/// Coalesces the off-main missing-folder checks. At most one runs at a time, so a stale network mount
/// can tie up at most one thread; requests made while one runs become exactly one follow-up check. A
/// result is applied only if nothing changed the recents since it started (the generation token), so
/// an older result never overwrites a newer state.
public struct MissingFolderCheckQueue: Sendable, Equatable {
  public private(set) var generation = 0
  private var isRunning = false
  private var isFollowUpRequested = false

  public init() {}

  /// A check was asked for. Returns the generation to start it under, or nil while one is running (a
  /// follow-up then starts when it finishes).
  public mutating func request() -> Int? {
    guard !isRunning else {
      isFollowUpRequested = true
      return nil
    }
    isRunning = true
    return generation
  }

  /// The recents changed: a running check's result is stale, and a fresh one follows it.
  public mutating func invalidate() {
    generation += 1
    if isRunning { isFollowUpRequested = true }
  }

  /// The check started under `started` finished. `apply`: its result is current. `next`: the generation
  /// to start the follow-up under, if one was asked for meanwhile.
  public mutating func finished(started: Int) -> (apply: Bool, next: Int?) {
    let apply = started == generation
    guard isFollowUpRequested else {
      isRunning = false
      return (apply, nil)
    }
    isFollowUpRequested = false
    return (apply, generation)
  }
}
