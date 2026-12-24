import AppKit
import CommandOSShell
import FileWorkspaceCore
import OSLog
import SessionPaneCore

/// App lifecycle hooks SwiftUI does not offer. Before quitting (⌘Q, the Dock, logout): ask about the
/// unsaved editor tabs of every project, shown or not; Cancel keeps Corc running. On the
/// way out: stop the usage monitor (an in-flight usage probe with it) and the agent automation, and end
/// every session's processes, which otherwise outlive the app (a Codex session did), and a login shell
/// still running.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  /// Set by `CommandOSApp` when it builds the model.
  static weak var appModel: AppModel?

  private static let log = Logger(subsystem: "dev.commandos.app", category: "quit")

  /// Before any window exists: no window tabs (no tab bar "+", no Merge All Windows), since a second
  /// workspace window over the same app model is not supported.
  func applicationWillFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
  }

  /// Closing the workspace window never quits: quitting ends every session's processes. Window ▸
  /// Corc brings the window back. (SwiftUI answers yes when a `Window` is the only scene.)
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// Playbooks' launch sweep, then its scheduler (`PlaybooksProviding`). Then a notification click
  /// that launched Corc may open the Playbooks window (`PlaybookNotificationRoute`). A snapshot
  /// run never gets here: it does not start the app's scenes or this delegate.
  func applicationDidFinishLaunching(_ notification: Notification) {
    Self.appModel?.playbooks?.startAfterLaunch()
    PlaybookNotificationRoute.launchFinished()
    // Corc's panel and asks (a snapshot run never gets here, and `start()` does nothing unless the run is live).
    Self.appModel?.corc?.start()
  }

  /// A recent project's folder may have come back (drive connected) or gone since the last check. While
  /// Corc stays active, the folders are checked again every few seconds (`MissingFolderPoll`).
  func applicationDidBecomeActive(_ notification: Notification) {
    Self.appModel?.refreshMissingProjects()
    Self.appModel?.missingFolderPoll?.setActive(true)
  }

  /// Another app is active: no polling; becoming active checks again.
  func applicationDidResignActive(_ notification: Notification) {
    Self.appModel?.missingFolderPoll?.setActive(false)
  }

  /// The unsaved-changes check first; Cancel keeps Corc running. Then Corc's stop (the asks, the call in flight, the
  /// panel) runs bounded by `CorcServices.quitLimit`, and the quit continues when it ends: this returns
  /// `.terminateLater`, and the closure passed to `beginQuit` is the ONLY reply. Nothing here waits: `stop()` needs
  /// the main actor to finish, so a wait on the main thread would deadlock.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard UnsavedChangesAlert.confirm(FileWorkspaceViewModel.liveWorkspaces, action: .quit) else { return .terminateCancel }
    guard let corc = Self.appModel?.corc else { return .terminateNow }
    corc.beginQuit { NSApp.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }

  /// Runs after Corc's stop has ended or hit its limit (`CorcServices.quitLimit`, 2 s). The sessions' shutdown
  /// below adds about 1.5 s at most, so quitting never hangs.
  func applicationWillTerminate(_ notification: Notification) {
    LoginShellEnvironmentResolver.endRunningShells()
    Self.appModel?.usage.stop()
    // Agent automation first: the bridge listener closes before its claim goes (core-three I1a #5).
    Self.appModel?.automation?.stop()
    // A running audit's SIGTERM grace overlaps the sessions' shutdown; its SIGKILL comes after.
    Self.appModel?.playbooks?.beginQuit()
    for report in LiveSessionRegistries.shared.shutDownAll() {
      let session = report.sessionID.uuidString
      for refusal in report.refusals {
        Self.log.error(
          "quit: session \(session, privacy: .public) refused to signal pid \(refusal.pid): \(refusal.reason, privacy: .public)")
      }
      if !report.survivors.isEmpty {
        Self.log.error(
          "quit: session \(session, privacy: .public) still running: \(String(describing: report.survivors), privacy: .public)")
      }
    }
    Self.appModel?.playbooks?.finishQuit()
  }
}
