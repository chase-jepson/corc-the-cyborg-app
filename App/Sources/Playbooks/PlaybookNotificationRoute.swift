import CommandOSShell
import OSLog
import SwiftUI

/// A click on a playbook notification opens the Playbooks window at that run (plan §3.11; lane PB4
/// owns this body, O1: body only), whatever windows are open: none (Corc keeps running with every
/// window closed), only Settings or Help, the main window with a sheet up (the sheet stays; this is
/// another window), or the Playbooks window on another run. It gets the notification's request
/// identifier, which `PlaybookNotifier` (PB3) sets to name the run: a plain String, so the click
/// reaches the main actor without the non-Sendable response.
///
/// The path: the provider is `AppDelegate.appModel?.playbooks`; its `run(forNotificationID:)` names
/// the run and `reveal(_:)` stores it as `runToReveal`. The route then opens the Playbooks window, or
/// brings it forward, with the menu bar's `openWindow` (`PlaybookRevealCommands`), which outlives every
/// window. The window selects `runToReveal`, comes forward and clears it with `reveal(nil)`.
/// `WindowRevealGate` decides when the route opens: once per click, and not before launch has finished
/// (a click that launched Corc waits for `AppDelegate`, so the main window still opens).
///
/// A request no window shows within `revealLifetime` is dropped: it must not pop the window up long
/// after the click (only possible if the window never opened). The run stays in the list, unread.
enum PlaybookNotificationRoute {
  /// Long enough for a click that launched Corc to reach the Playbooks window.
  static let revealLifetime: Duration = .seconds(15)

  @MainActor private static var gate = WindowRevealGate<PlaybookRunRef>()
  /// The menu bar's, from `PlaybookRevealCommands`; nil only before the commands are first built.
  @MainActor private static var openWindow: OpenWindowAction?
  private static let log = Logger(subsystem: "dev.commandos.app", category: "playbooks")

  @MainActor
  static func open(notificationID: String) {
    guard let playbooks = AppDelegate.appModel?.playbooks,
      let run = playbooks.run(forNotificationID: notificationID)
    else { return }
    open(run: run)
  }

  /// The same reveal for `run`, asked for in the app: Corc's bubble, ✓ Review on a playbook that needs review
  /// (step 6 U2; the window selects the playbook's row, and the run when it has one).
  @MainActor
  static func open(run: PlaybookRunRef) {
    guard let playbooks = AppDelegate.appModel?.playbooks else { return }
    playbooks.reveal(run)
    bringForward(gate.requested(run))
    Task { @MainActor in
      try? await Task.sleep(for: revealLifetime)
      // By run, not by click: the same run clicked twice while both wait on a launch slower than
      // `revealLifetime` is dropped with the first click. Left so: `runToReveal` holds only the run,
      // so this timer clears the second click's request either way (review-reveal LOW-2).
      gate.dropped(run)
      guard let playbooks = AppDelegate.appModel?.playbooks, playbooks.runToReveal == run else { return }
      playbooks.reveal(nil)
    }
  }

  /// Opens the Playbooks window, or brings it forward, with the menu bar's opener: Corc's bubble on the unreadable
  /// playbooks ask (step 6 U2, review-u2 LOW-4). No run to select.
  @MainActor
  static func showWindow() {
    Task { @MainActor in openWindow?(id: PlaybooksView.windowID) }
  }

  /// From `AppDelegate.applicationDidFinishLaunching`: the main window is up, so opening another window
  /// no longer keeps SwiftUI from opening it.
  @MainActor
  static func launchFinished() {
    if openWindow == nil {
      log.error("no window opener at launch: a playbook notification click cannot open the Playbooks window")
    }
    bringForward(gate.launchFinished())
  }

  /// From `PlaybookRevealCommands`, on every build of its body.
  @MainActor
  static func useWindowOpener(_ action: OpenWindowAction) {
    openWindow = action
    bringForward(gate.openerArrived())
  }

  /// Opens the Playbooks window, or brings it forward, a turn later: `useWindowOpener` runs while
  /// SwiftUI builds the menu bar, where opening a window would change state mid-update.
  @MainActor
  private static func bringForward(_ run: PlaybookRunRef?) {
    guard run != nil else { return }
    Task { @MainActor in openWindow?(id: PlaybooksView.windowID) }
  }
}
