import UserNotifications

/// macOS's notification settings for Corc, as far as they decide whether its notifications show
/// ON SCREEN (a banner or an alert), not only in Notification Center. Agents quiet Claude's own banners
/// only while they do ("one banner, never zero", orchestrator call and review 2026-09-30). Read by the
/// app on each permission check; `NotificationAuthorization` stays the notice's coarser view.
public struct NotificationBannerSettings: Sendable, Equatable {
  public let authorization: UNAuthorizationStatus
  public let alertSetting: UNNotificationSetting
  public let alertStyle: UNAlertStyle

  public init(authorization: UNAuthorizationStatus, alertSetting: UNNotificationSetting, alertStyle: UNAlertStyle) {
    self.authorization = authorization
    self.alertSetting = alertSetting
    self.alertStyle = alertStyle
  }

  /// Authorized, alerts enabled, and a style other than None. Provisional delivers quietly to
  /// Notification Center; a status a later macOS adds counts as no banner.
  public var showsBanners: Bool {
    switch authorization {
    case .authorized: alertSetting == .enabled && alertStyle != .none
    case .notDetermined, .denied, .provisional, .ephemeral: false
    @unknown default: false
    }
  }
}
