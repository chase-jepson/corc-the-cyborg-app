import Foundation

/// When the History tab says "No Commits" — the same rule as the Changes tab's "No Changes". Review
/// 2026-10-01 (G1): it showed whenever the list was empty, so also before the first `git log`
/// finished, and next to the error line after one failed.
public enum GitHistoryEmptyState {
  /// The last `git log` worked (a new repository's unborn HEAD counts) and listed no commits.
  /// `hasLoadedLog` is false before the first load and after a failed one.
  public static func showsNoCommits(log: [GitLogEntry], hasLoadedLog: Bool, errors: GitPanelErrors) -> Bool {
    hasLoadedLog && !errors.hasFailed(.history) && log.isEmpty
  }
}
