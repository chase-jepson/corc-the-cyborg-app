import XCTest

@testable import SessionPaneCore

/// QA 2026-09-29: macOS reported notifications Denied for CommandOS, so every waiting alert was
/// dropped and nothing said so.
final class NotificationsOffNoticeTests: XCTestCase {
  func testHiddenUntilMacOSAnswers() {
    XCTAssertFalse(NotificationsOffNotice().isVisible)
  }

  func testDeniedShowsTheNotice() {
    XCTAssertTrue(NotificationsOffNotice().updated(status: .denied).isVisible)
  }

  func testAllowedHidesTheNotice() {
    XCTAssertFalse(NotificationsOffNotice().asked().updated(status: .allowed).isVisible)
  }

  /// Before asking, the macOS prompt is still to come; after asking, no answer means no alerts.
  func testUnansweredShowsTheNoticeOnlyAfterAsking() {
    let unanswered = NotificationsOffNotice().updated(status: .notDetermined)
    XCTAssertFalse(unanswered.isVisible)
    XCTAssertTrue(unanswered.asked().isVisible)
  }

  func testADismissedNoticeStaysHiddenWhileDenied() {
    let dismissed = NotificationsOffNotice().updated(status: .denied).dismissed()
    XCTAssertFalse(dismissed.isVisible)
    XCTAssertFalse(dismissed.updated(status: .denied).isVisible)
    XCTAssertFalse(NotificationsOffNotice(isDismissed: true).updated(status: .denied).isVisible)
  }

  /// Review 2026-09-29: a dismissal was forever — denied again after being allowed, no notice.
  func testTurningNotificationsOnForgetsTheDismissal() {
    let dismissed = NotificationsOffNotice().updated(status: .denied).dismissed()
    let allowed = dismissed.updated(status: .allowed)
    XCTAssertFalse(allowed.isDismissed)
    XCTAssertTrue(allowed.updated(status: .denied).isVisible)
  }

  func testOnlyAnUnansweredQuestionIsAskedAndOnlyOnce() {
    XCTAssertTrue(NotificationsOffNotice().updated(status: .notDetermined).shouldRequestAuthorization)
    XCTAssertFalse(NotificationsOffNotice().updated(status: .notDetermined).asked().shouldRequestAuthorization)
    XCTAssertFalse(NotificationsOffNotice().updated(status: .denied).shouldRequestAuthorization)
    XCTAssertFalse(NotificationsOffNotice().updated(status: .allowed).shouldRequestAuthorization)
  }
}
