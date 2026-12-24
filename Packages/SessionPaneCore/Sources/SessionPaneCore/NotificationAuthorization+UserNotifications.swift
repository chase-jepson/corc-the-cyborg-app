import UserNotifications

extension NotificationAuthorization {
  /// macOS's answer: authorized, provisional and ephemeral all let alerts appear.
  public init(_ status: UNAuthorizationStatus) {
    switch status {
    case .notDetermined: self = .notDetermined
    case .denied: self = .denied
    case .authorized, .provisional, .ephemeral: self = .allowed
    @unknown default: self = .allowed
    }
  }
}
