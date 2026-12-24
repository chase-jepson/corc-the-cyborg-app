import UserNotifications
import XCTest

@testable import SessionPaneCore

/// macOS's answer as CommandOS reads it: provisional lets alerts appear, like authorized. (`ephemeral`
/// is unavailable on macOS, so it cannot be built here.)
final class NotificationAuthorizationTests: XCTestCase {
  func testEachMacOSStatusSaysWhetherAlertsCanAppear() {
    XCTAssertEqual(NotificationAuthorization(UNAuthorizationStatus.authorized), .allowed)
    XCTAssertEqual(NotificationAuthorization(UNAuthorizationStatus.provisional), .allowed)
    XCTAssertEqual(NotificationAuthorization(UNAuthorizationStatus.denied), .denied)
    XCTAssertEqual(NotificationAuthorization(UNAuthorizationStatus.notDetermined), .notDetermined)
  }
}
