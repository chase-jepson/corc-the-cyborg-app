import OrchestrationCore
import SessionPaneCore
import UsageCore
import UserNotifications

/// The app's notification-center delegate. macOS hides notifications while Corc is frontmost —
/// right when an agent alarm (`AgentNotice`) fires, ~2 s after a Relaunch. Those, the opt-in usage
/// threshold alerts (`UsageAlertNotification`), and waiting alerts (`WaitingAlertPolicy`, posted only
/// for a pane you cannot see — another project, or behind a maximized pane), and playbook results
/// (`PlaybookNotifier`) are shown as a banner anyway, with no sound; any other notification keeps the
/// default (not shown while frontmost). A click on a playbook result opens its run.
final class AgentNoticePresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
  /// The center holds its delegate weakly; this keeps it alive for the app's life.
  private static let shared = AgentNoticePresenter()

  static func install() {
    AppNotificationCenter.current.delegate = shared
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let category = notification.request.content.categoryIdentifier
    let showsWhileFrontmost =
      AgentNoticeCategory.showsWhileFrontmost(category) || UsageAlertNotification.showsWhileFrontmost(category)
      || WaitingAlertPolicy.showsWhileFrontmost(category) || PlaybookNotifier.showsWhileFrontmost(category)
    return showsWhileFrontmost ? [.banner, .list] : []
  }

  /// A click on a notification. macOS brings Corc forward for every one; only a playbook result
  /// does more.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let request = response.notification.request
    guard PlaybookNotifier.isPlaybookNotice(request.content.categoryIdentifier) else { return }
    // Only the String crosses to the main actor: the response is not Sendable.
    let notificationID = request.identifier
    await PlaybookNotificationRoute.open(notificationID: notificationID)
  }
}
