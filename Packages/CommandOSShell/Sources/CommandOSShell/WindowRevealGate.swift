/// When an app-level request brings its window forward: a notification click that opens the Playbooks
/// window at a run. The app opens the window itself, with an `openWindow` the menu bar's commands hold
/// for as long as it runs. So which windows are open, and a sheet on the main window, change nothing:
/// the window opens if it is closed and comes forward if it is open (lane-reveal probe, 2026-09-30).
///
/// The gate decides only when, and how often:
/// - Once per click. The commands hand the opener over again on every rebuild; that never reopens.
/// - Not before launch has finished. A window opened mid-launch stops SwiftUI from opening the main
///   window at all (same probe), so a click that launched the app waits for launch to end.
/// - Not before an opener exists. A click that comes first waits for it.
/// - Never after the click was dropped unopened: a late launch or opener must not pop the window up
///   long after the click.
public struct WindowRevealGate<Request: Equatable> {
  /// The newest click not yet opened. Nil once it opens or is dropped.
  public private(set) var pending: Request?
  public private(set) var hasLaunched = false
  public private(set) var hasOpener = false

  public init() {}

  private var isReady: Bool { hasLaunched && hasOpener }

  /// A click asked for `request`. Returns it when the window opens now; nil when it waits.
  public mutating func requested(_ request: Request) -> Request? {
    guard isReady else {
      pending = request
      return nil
    }
    return request
  }

  /// The app finished launching: its first window is up. Returns a waiting click to open now.
  public mutating func launchFinished() -> Request? {
    hasLaunched = true
    return takePending()
  }

  /// The menu bar's commands handed over their opener (on every build of their body). Returns a
  /// waiting click to open now.
  public mutating func openerArrived() -> Request? {
    hasOpener = true
    return takePending()
  }

  /// `request` ended unopened (its lifetime ran out): it never opens later. A newer click stays.
  public mutating func dropped(_ request: Request) {
    if pending == request { pending = nil }
  }

  /// The waiting click, once the app is ready; taken, so it opens once.
  private mutating func takePending() -> Request? {
    guard isReady, let request = pending else { return nil }
    pending = nil
    return request
  }
}
