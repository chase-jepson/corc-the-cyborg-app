import Foundation
import TerminalCore

/// Every live `SessionRegistry` in the app, so quitting can end every session whichever part of the
/// app launched it (the shell registry and the agent launcher each own one). Held weakly: a registry
/// that is gone has no sessions left to end.
public final class LiveSessionRegistries: @unchecked Sendable {
  /// The app's one list; every registry joins it unless given another (tests use their own).
  public static let shared = LiveSessionRegistries()

  private let lock = NSLock()
  private var registries: [WeakRegistry] = []

  public init() {}

  /// How long quit waits, in all, for panes still between fork and exec.
  static let identityWaitSeconds: TimeInterval = 1

  func add(_ registry: SessionRegistry) {
    lock.lock()
    defer { lock.unlock() }
    registries = registries.filter { $0.registry != nil } + [WeakRegistry(registry: registry)]
  }

  /// A theme switch: tell every pane of every live registry whose program asked (mode 2031) that the
  /// terminal is now dark or light (`SessionRegistry.reportColorScheme`).
  public func reportColorScheme(isDark: Bool) {
    lock.lock()
    let live = registries.compactMap(\.registry)
    lock.unlock()
    for registry in live { registry.reportColorScheme(isDark: isDark) }
  }

  /// Quit: unregister every pane of every live registry, then end all their process trees at once —
  /// SIGHUP, one shared grace, then SIGKILL (`ProcessTreeController.shutDown`). Bounded (about
  /// 1.5 s at most), so a quit never hangs. Returns one report per pane.
  @discardableResult
  public func shutDownAll() -> [TeardownReport] {
    lock.lock()
    let live = registries.compactMap(\.registry)
    lock.unlock()
    let panes = live.flatMap { $0.detachAll() }
    panes.forEach { $0.hide() }
    // A pane launched a moment ago may not have exec'd yet: wait for identities under one short
    // shared deadline, so quit stays bounded. One still before exec then has no identity to anchor on:
    // SIGKILL it by pid and group while it is unreaped (`PTYSession.killUnreapedChild`).
    let identityDeadline = Date().addingTimeInterval(Self.identityWaitSeconds)
    var trees: [ProcessTreeController] = []
    for pane in panes {
      if let tree = pane.processTree(waitingUpTo: max(0, identityDeadline.timeIntervalSinceNow)) {
        trees.append(tree)
      } else {
        pane.session.killUnreapedChild()
      }
    }
    return ProcessTreeController.shutDown(trees)
  }
}

private struct WeakRegistry {
  weak var registry: SessionRegistry?
}
