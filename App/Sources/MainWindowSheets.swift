import AppKit
import CommandOSShell
import Observation

/// Whether the workspace window has a sheet up — Worktrees, Agents, Quick Open, Go to Line, an alert
/// or a confirmation. While one is up, the Project menu, Open Project… and the Sessions menu's
/// New Session…, Worktrees… and Agents… stay off: a project switch would drop the sheet mid-task. The
/// window's own toolbar is blocked by the sheet. `SheetPresence` reads `attachedSheet` again after
/// each sheet notice (and each time the window becomes key), so a lost notice heals on the next one.
@MainActor
@Observable
final class MainWindowSheets {
  private(set) var presence: SheetPresence?
  @ObservationIgnored private weak var window: NSWindow?
  @ObservationIgnored private var observers: [NSObjectProtocol] = []

  var isSheetUp: Bool { presence?.isSheetUp ?? false }

  /// Watches `window`'s sheets from now on; the workspace view reports its window on every update, so
  /// the same window again changes nothing.
  func observe(_ window: NSWindow) {
    guard window !== self.window else { return }
    let center = NotificationCenter.default
    observers.forEach(center.removeObserver)
    self.window = window
    let presence = SheetPresence(
      isSheetAttached: { [weak window] in window?.attachedSheet != nil },
      nextTurn: { work in DispatchQueue.main.async { MainActor.assumeIsolated { work() } } })
    self.presence = presence
    let notices: [(NSNotification.Name, SheetNotice)] = [
      (NSWindow.willBeginSheetNotification, .began),
      (NSWindow.didEndSheetNotification, .ended),
      (NSWindow.didBecomeKeyNotification, .windowBecameKey),
    ]
    observers = notices.map { name, notice in
      center.addObserver(forName: name, object: window, queue: .main) { [weak presence] _ in
        MainActor.assumeIsolated { presence?.noticed(notice) }
      }
    }
  }
}
