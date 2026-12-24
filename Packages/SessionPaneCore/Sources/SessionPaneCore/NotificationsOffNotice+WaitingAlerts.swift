/// A8: the permission side of Settings ▸ "Notify when an agent is waiting". While it is off nothing
/// needs macOS permission for waiting alerts, so the Sessions notice "Notifications are off for
/// Corc" hides and launch does not ask. The notice's own state (asked, dismissed) is kept, so
/// turning it back on shows exactly what it would have shown.
extension NotificationsOffNotice {
  public func isVisible(waitingAlertsEnabled: Bool) -> Bool {
    waitingAlertsEnabled && isVisible
  }

  public func shouldRequestAuthorization(waitingAlertsEnabled: Bool) -> Bool {
    waitingAlertsEnabled && shouldRequestAuthorization
  }
}
