import XCTest

@testable import SessionPaneCore

/// A8: with "Notify when an agent is waiting" off, nothing needs the permission for waiting alerts —
/// the Sessions notice "Notifications are off for Corc" hides, and launch does not ask macOS.
final class NotificationsOffNoticeWaitingAlertsTests: XCTestCase {
  func testTheNoticeHidesWhileWaitingAlertsAreOff() {
    let denied = NotificationsOffNotice().updated(status: .denied)
    XCTAssertTrue(denied.isVisible(waitingAlertsEnabled: true))
    XCTAssertFalse(denied.isVisible(waitingAlertsEnabled: false))
  }

  func testLaunchDoesNotAskWhileWaitingAlertsAreOff() {
    let unanswered = NotificationsOffNotice().updated(status: .notDetermined)
    XCTAssertTrue(unanswered.shouldRequestAuthorization(waitingAlertsEnabled: true))
    XCTAssertFalse(unanswered.shouldRequestAuthorization(waitingAlertsEnabled: false))
  }

  func testTurningThemOnDoesNotShowANoticeTheOwnerDismissed() {
    let dismissed = NotificationsOffNotice().updated(status: .denied).dismissed()
    XCTAssertFalse(dismissed.isVisible(waitingAlertsEnabled: true))
  }
}
