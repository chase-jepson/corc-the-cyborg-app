import Foundation
import UsageCore
import UserNotifications

/// Posts the opt-in usage notifications at 75/90 % (plan §3 Alerts, Q3, S3.3). Which alerts post is
/// decided by the pure, tested `UsageAlertGate` (nothing until Chase opts in; at most one per
/// account, window and threshold every 30 min); this type only subscribes, asks permission, and posts.
/// Separate from `WaitingAlertMonitor` (A10).
///
/// Started by `UsageStore.start()` at app launch, before any probe can run, so no crossing is missed
/// and no view has to be on screen. One per app, so its subscription and cooldowns live as long as it.
@MainActor
final class UsageAlertNotifier {
  static let shared = UsageAlertNotifier()

  private let optIn = UsageAlertOptIn(defaults: AppDefaults.store)
  private var gate = UsageAlertGate()
  private var subscription: Task<Void, Never>?
  private weak var followedStore: UsageStore?

  /// Subscribes to `usage`'s threshold alerts for the rest of the app's life. Calling it again for
  /// the same store does nothing.
  func start(following usage: UsageStore) {
    if subscription != nil, followedStore === usage { return }
    subscription?.cancel()
    followedStore = usage
    let alerts = usage.makeThresholdAlerts()
    subscription = Task { [weak self] in
      for await alert in alerts {
        self?.handle(alert)
      }
    }
  }

  /// The "Notify at 75% and 90%" toggle. Permission is asked only when Chase turns alerts on.
  func setAlertsEnabled(_ enabled: Bool) {
    optIn.isEnabled = enabled
    guard enabled else { return }
    AppNotificationCenter.current.requestAuthorization(options: [.alert]) { _, error in
      if let error { NSLog("Corc: usage notification permission request failed: \(error)") }
    }
  }

  private func handle(_ alert: ThresholdAlert) {
    guard let notification = gate.admit(alert, isOptedIn: optIn.isEnabled, now: Date()) else { return }
    let content = UNMutableNotificationContent()
    content.title = notification.title
    content.body = notification.body
    content.categoryIdentifier = UsageAlertNotification.categoryIdentifier
    content.sound = nil
    let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
    AppNotificationCenter.current.add(request) { error in
      if let error { NSLog("Corc: couldn't post usage notification: \(error)") }
    }
  }
}
