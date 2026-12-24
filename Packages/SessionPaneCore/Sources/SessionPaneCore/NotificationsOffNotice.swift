/// Whether macOS lets Corc show its notifications.
public enum NotificationAuthorization: Sendable, Equatable {
  /// Never answered.
  case notDetermined
  case denied
  /// Authorized, provisional, or ephemeral: alerts can appear.
  case allowed
}

/// The Sessions notice "Notifications are off for Corc". macOS drops a denied app's "waiting on
/// you" alerts silently, so Sessions says so — until Chase dismisses it or turns notifications on.
/// Turning them on forgets the dismissal, so turning them off again later shows the notice again.
/// Pure and immutable — the app layer asks macOS, persists `isDismissed`, and draws the notice.
public struct NotificationsOffNotice: Sendable, Equatable {
  /// nil until macOS has answered the first check.
  public let status: NotificationAuthorization?
  public let hasAsked: Bool
  public let isDismissed: Bool

  public init(status: NotificationAuthorization? = nil, hasAsked: Bool = false, isDismissed: Bool = false) {
    self.status = status
    self.hasAsked = hasAsked
    self.isDismissed = isDismissed
  }

  /// Visible while alerts cannot appear — denied, or still unanswered after asking — and not dismissed.
  public var isVisible: Bool {
    guard !isDismissed, let status else { return false }
    switch status {
    case .allowed: return false
    case .denied: return true
    case .notDetermined: return hasAsked
    }
  }

  /// Ask macOS only while the question is unanswered and not yet asked; it shows its prompt that once.
  public var shouldRequestAuthorization: Bool {
    status == .notDetermined && !hasAsked
  }

  /// macOS answered `status`. Allowed forgets a dismissal.
  public func updated(status: NotificationAuthorization) -> NotificationsOffNotice {
    NotificationsOffNotice(status: status, hasAsked: hasAsked, isDismissed: isDismissed && status != .allowed)
  }

  /// The permission request came back.
  public func asked() -> NotificationsOffNotice {
    NotificationsOffNotice(status: status, hasAsked: true, isDismissed: isDismissed)
  }

  public func dismissed() -> NotificationsOffNotice {
    NotificationsOffNotice(status: status, hasAsked: hasAsked, isDismissed: true)
  }
}
