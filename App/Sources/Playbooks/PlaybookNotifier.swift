import Foundation
import PlaybookCore
import PlaybookRunner
import UserNotifications

/// Playbook result notifications (plan D2; lane PB3 owns this body). Posted in
/// `PlaybookNoticeCategory`, which `AgentNoticePresenter` shows while Corc is frontmost and
/// routes on click. Which runs notify is `PlaybookNotice.make` (tested in PlaybookRunner): new or
/// reopened findings, unreadable findings, a fence breach, a failure, a stop for usage, a self-pause
/// — never a quiet run, a stop by Chase or a skipped slot. The request identifier names the run
/// (`PlaybookNoticeID`), so a click opens it.
enum PlaybookNotifier {
  static func isPlaybookNotice(_ categoryIdentifier: String) -> Bool {
    categoryIdentifier == PlaybookNoticeCategory.identifier
  }

  static func showsWhileFrontmost(_ categoryIdentifier: String) -> Bool {
    PlaybookNoticeCategory.showsWhileFrontmost(categoryIdentifier)
  }

  /// macOS drops it silently when Corc may not notify; the run stays unread in the list.
  static func post(_ notice: PlaybookNotice) {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.categoryIdentifier = PlaybookNoticeCategory.identifier
    let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
    AppNotificationCenter.current.add(request) { error in
      if let error { NSLog("Corc: couldn't post a playbook notification: \(error)") }
    }
  }

  /// Set once the first Turn On has asked (or found the question already answered).
  static let askedPermissionKey = "commandos.playbooks.askedNotificationPermission"

  /// PB3 #5: the first Turn On asks macOS for permission — only then, and only if nothing asked
  /// before (Settings ▸ waiting alerts may already have).
  @MainActor
  static func askPermissionOnFirstTurnOn() {
    guard !AppDefaults.store.bool(forKey: askedPermissionKey) else { return }
    AppDefaults.store.set(true, forKey: askedPermissionKey)
    AppNotificationCenter.current.getNotificationSettings { settings in
      guard settings.authorizationStatus == .notDetermined else { return }
      AppNotificationCenter.current.requestAuthorization(options: [.alert]) { _, error in
        if let error { NSLog("Corc: notification permission request failed: \(error)") }
      }
    }
  }
}
