import UserNotifications
import XCTest

@testable import SessionPaneCore

/// Review 2026-09-30: authorized is not enough for a banner to appear. Quieting Claude's banners on a
/// Mac where CommandOS's own land only in Notification Center would leave no banner at all.
final class NotificationBannerSettingsTests: XCTestCase {
  private func banners(
    _ authorization: UNAuthorizationStatus, _ alertSetting: UNNotificationSetting = .enabled,
    _ alertStyle: UNAlertStyle = .banner
  ) -> Bool {
    NotificationBannerSettings(authorization: authorization, alertSetting: alertSetting, alertStyle: alertStyle)
      .showsBanners
  }

  func testAuthorizedWithBannersOrAlertsOnShows() {
    XCTAssertTrue(banners(.authorized, .enabled, .banner))
    XCTAssertTrue(banners(.authorized, .enabled, .alert))
  }

  /// System Settings ▸ Notifications ▸ CommandOS, alert style None: still authorized, no banner.
  func testAlertStyleNoneShowsNothing() {
    XCTAssertFalse(banners(.authorized, .enabled, .none))
  }

  func testAlertsDisabledOrUnsupportedShowNothing() {
    XCTAssertFalse(banners(.authorized, .disabled))
    XCTAssertFalse(banners(.authorized, .notSupported))
  }

  /// Provisional delivers quietly to Notification Center — no banner.
  func testProvisionalShowsNothing() {
    XCTAssertFalse(banners(.provisional))
  }

  func testDeniedOrUnansweredShowsNothing() {
    XCTAssertFalse(banners(.denied))
    XCTAssertFalse(banners(.notDetermined))
  }

  /// A status a later macOS adds counts as no banner: two banners at worst, never zero.
  func testAnUnknownStatusShowsNothing() {
    XCTAssertFalse(banners(UNAuthorizationStatus(rawValue: 99)!))
  }
}
