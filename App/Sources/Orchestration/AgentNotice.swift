import CorcAsksCore
import Foundation
import OrchestrationCore
import UserNotifications

/// A plain macOS notification about an agent session, for problems found after its launch returned
/// (there is no launch message left to show them in). Permission is asked by `WaitingAlertMonitor`
/// only while waiting alerts are on (Settings ▸ Notifications & Usage): with them off on a Mac that
/// never answered the question, macOS drops these notices silently. Shown even while Corc is
/// frontmost (see `AgentNoticePresenter`).
///
/// The ONE poster of the rotation, limit, failover, message and Codex conversation notices (step 6 U2 #5, plan §4.4
/// SHOULD-2): each call site says what its notice is about (`CorcNoticeMap.Post`), and the poster keeps a map of what
/// it LAST posted under each id. Corc's asks sweep it after every snapshot: an id leaves Notification Center only when
/// its last post's ask left the feed. Nothing reads delivered notifications back, so a "Rotated" notice that reused
/// the id stays, and a notification posted before a relaunch is not in the map and stays, as before.
@MainActor
enum AgentNotice {
  /// What the poster last posted under each id (CorcAsksCore README, contract step 5).
  private static var map = CorcNoticeMap()

  /// Posts the notice and records it under `id`. Post it in the same main-actor turn as its banner's publish: the
  /// sweep runs a turn later, so it never sees the slot without its ask.
  static func post(id: String, title: String, body: String, about post: CorcNoticeMap.Post) {
    map = map.posting(id: id, post)
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = AgentNoticeCategory.identifier
    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    AppNotificationCenter.current.add(request) { error in
      if let error { NSLog("Corc: couldn't post an agent notification: \(error)") }
    }
  }

  /// After a snapshot of the asks (`liveAsks`: every ask in the feed, put off or not): removes the notices whose last
  /// post's ask left, from the map and from Notification Center.
  static func sweep(liveAsks: Set<CorcAskID>) {
    let sweep = map.sweep(liveAsks: liveAsks)
    map = sweep.map
    guard !sweep.remove.isEmpty else { return }
    AppNotificationCenter.current.removeDeliveredNotifications(withIdentifiers: sweep.remove)
  }
}
