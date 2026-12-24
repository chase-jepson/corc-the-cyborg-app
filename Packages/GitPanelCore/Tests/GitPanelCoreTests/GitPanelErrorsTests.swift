import XCTest

@testable import GitPanelCore

/// QA 2026-09-30: a Git panel error vanished on the next auto-refresh, before it could be read. A
/// failed action now stays until it is dismissed or that action succeeds; a failed load clears when
/// that load next works.
final class GitPanelErrorsTests: XCTestCase {
  func testAFailedActionOutlastsEveryRefresh() {
    var errors = GitPanelErrors()
    errors.actionFailed(.push, message: "rejected: fetch first")
    for load: GitPanelErrors.Load in [.status, .branches, .history, .stashes, .diff, .status] {
      errors.loadSucceeded(load)
    }
    XCTAssertEqual(errors.message, "rejected: fetch first")
  }

  func testTheSameActionSucceedingClearsIt() {
    var errors = GitPanelErrors()
    errors.actionFailed(.push, message: "rejected: fetch first")
    errors.actionSucceeded(.push)
    XCTAssertNil(errors.message)
  }

  /// Staging a file does not fix a commit that a hook refused.
  func testAnotherActionSucceedingKeepsIt() {
    var errors = GitPanelErrors()
    errors.actionFailed(.commit, message: "pre-commit hook failed")
    errors.actionSucceeded(.stage)
    XCTAssertEqual(errors.message, "pre-commit hook failed")
  }

  func testDismissClearsWhatIsShowing() {
    var errors = GitPanelErrors()
    errors.actionFailed(.pull, message: "not possible to fast-forward")
    errors.loadFailed(.history, message: "bad revision")
    errors.dismiss()
    XCTAssertNil(errors.message)
    XCTAssertFalse(errors.hasFailed(.status))
  }

  func testALoadErrorClearsWhenThatLoadWorksAgain() {
    var errors = GitPanelErrors()
    errors.loadFailed(.status, message: "index.lock exists")
    errors.loadSucceeded(.history)
    XCTAssertEqual(errors.message, "index.lock exists")
    XCTAssertTrue(errors.hasFailed(.status))
    errors.loadSucceeded(.status)
    XCTAssertNil(errors.message)
    XCTAssertFalse(errors.hasFailed(.status))
  }

  /// What Chase ran is what he needs to read first; the newest of each kind wins.
  func testAnActionsErrorShowsBeforeALoadsAndTheNewestWins() {
    var errors = GitPanelErrors()
    errors.loadFailed(.status, message: "status failed")
    errors.actionFailed(.push, message: "push failed")
    errors.loadFailed(.branches, message: "branches failed")
    XCTAssertEqual(errors.message, "push failed")
    errors.actionFailed(.commit, message: "commit failed")
    XCTAssertEqual(errors.message, "commit failed")
    errors.actionSucceeded(.commit)
    XCTAssertEqual(errors.message, "branches failed")
    errors.loadSucceeded(.branches)
    XCTAssertEqual(errors.message, "status failed")
  }

  /// Review 2026-09-30: "No Changes" hid while any load had failed — a history failure lingered
  /// across the Changes/History switch. Only the status load says whether the tree is clean.
  func testOnlyAFailedStatusLoadSaysTheTreeIsUnknown() {
    var errors = GitPanelErrors()
    errors.loadFailed(.history, message: "bad revision")
    errors.loadFailed(.diff, message: "diff failed")
    XCTAssertFalse(errors.hasFailed(.status))
    errors.loadFailed(.status, message: "status failed")
    XCTAssertTrue(errors.hasFailed(.status))
  }

  /// A diff that failed for one file says nothing about the next file selected.
  func testClearingALoadDropsOnlyItsError() {
    var errors = GitPanelErrors()
    errors.loadFailed(.status, message: "status failed")
    errors.loadFailed(.diff, message: "diff failed")
    errors.clear(.diff)
    XCTAssertEqual(errors.message, "status failed")
    XCTAssertFalse(errors.hasFailed(.diff))
  }
}
