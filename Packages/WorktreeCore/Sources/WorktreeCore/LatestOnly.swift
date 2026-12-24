import Foundation

/// Keeps only the newest of overlapping refreshes: one that started earlier but finishes later must
/// not overwrite a newer result (review 2026-09-30, the "Worktrees (N)" count).
public struct LatestOnly: Sendable {
  private var latest = 0

  public init() {}

  /// Starts a refresh; hand its ticket to `isLatest` when it finishes.
  public mutating func begin() -> Int {
    latest += 1
    return latest
  }

  public func isLatest(_ ticket: Int) -> Bool {
    ticket == latest
  }
}
