import XCTest

@testable import GitPanelCore

/// Review 2026-10-01 (G1): "No Commits" showed before the first `git log` finished and next to the
/// error line after one failed. Like "No Changes", it now shows only after a load that worked.
final class GitHistoryEmptyStateTests: XCTestCase {
  private let commit = GitLogEntry(hash: "abc1234", author: "T", date: nil, subject: "base")

  func testAnEmptyHistoryThatLoadedSaysNoCommits() {
    XCTAssertTrue(GitHistoryEmptyState.showsNoCommits(log: [], hasLoadedLog: true, errors: GitPanelErrors()))
  }

  func testNothingShowsBeforeTheFirstLoad() {
    XCTAssertFalse(GitHistoryEmptyState.showsNoCommits(log: [], hasLoadedLog: false, errors: GitPanelErrors()))
  }

  /// The error line says why the list is empty; "No Commits" next to it would say the wrong thing.
  func testNothingShowsWhileTheHistoryLoadHasFailed() {
    var errors = GitPanelErrors()
    errors.loadFailed(.history, message: "fatal: bad object HEAD")
    XCTAssertFalse(GitHistoryEmptyState.showsNoCommits(log: [], hasLoadedLog: true, errors: errors))
  }

  /// Another load's failure says nothing about the history.
  func testAnotherLoadFailingStillSaysNoCommits() {
    var errors = GitPanelErrors()
    errors.loadFailed(.status, message: "index.lock exists")
    XCTAssertTrue(GitHistoryEmptyState.showsNoCommits(log: [], hasLoadedLog: true, errors: errors))
  }

  func testAHistoryWithCommitsNeverSaysNoCommits() {
    XCTAssertFalse(GitHistoryEmptyState.showsNoCommits(log: [commit], hasLoadedLog: true, errors: GitPanelErrors()))
  }
}
