import Foundation
import UserNotifications

/// The app's one way to reach macOS's notification center. On a normal launch it is
/// `UNUserNotificationCenter.current()`. A snapshot run must never reach it — asking could put a
/// permission prompt on Chase's screen — so there it stops the run instead (exit 71), from any thread.
enum AppNotificationCenter {
  static var current: UNUserNotificationCenter {
    if SnapshotMode.isActive {
      FileHandle.standardError.write(Data("Corc snapshot: the app reached for the notification center; stopped\n".utf8))
      exit(SnapshotRunner.ExitCode.visible)
    }
    return UNUserNotificationCenter.current()
  }
}
