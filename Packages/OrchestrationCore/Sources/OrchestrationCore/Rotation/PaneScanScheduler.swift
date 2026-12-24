import CommandOSShell
import Foundation

/// Runs each pane's protected-operation scan on its own thread, one at a time per pane (review-f3 B4). A
/// slow scan — git on a stalled mount — delays only its own pane: every other pane's scan starts and
/// reports at once, and a pane whose scan still runs is skipped at the next tick, never queued behind it.
@MainActor
public final class PaneScanScheduler {
  private var running: Set<UUID> = []

  public init() {}

  /// The panes whose scan runs now.
  public var scanning: Set<UUID> { running }

  /// Starts `scan` for `pane` on its own thread, unless one runs for it already; `done` gets the result
  /// on the main actor. False when it was skipped.
  @discardableResult
  public func start<Result: Sendable>(
    _ pane: UUID, scan: @escaping @Sendable () -> Result, done: @escaping @MainActor (Result) -> Void
  ) -> Bool {
    guard running.insert(pane).inserted else { return false }
    Task { @MainActor in
      let result = await OwnThread.run(scan)
      self.running.remove(pane)
      done(result)
    }
    return true
  }
}
