import CommandOSShell
import Foundation

/// Stops one run from another thread: Stop in the window, the mid-run usage stop (A9), and quit
/// (O2: `beginQuit` stops, `finishQuit` kills). The first reason given is the one recorded. A stop
/// before the agent starts means it never starts.
public final class PlaybookRunControl: @unchecked Sendable {
  /// Handed to `BoundedProcess`.
  public let process = BoundedProcessControl()
  private let lock = NSLock()
  private var storedReason: PlaybookStopReason?

  public init() {}

  /// SIGTERM to the agent's tree, then SIGKILL after `AuditCommand.killGrace`.
  public func stop(_ reason: PlaybookStopReason) {
    record(reason)
    process.stop()
  }

  /// SIGKILL to the agent's tree now, also during a grace already under way.
  public func kill(_ reason: PlaybookStopReason) {
    record(reason)
    process.kill()
  }

  public var stopReason: PlaybookStopReason? { lock.withLock { storedReason } }

  /// SIGKILL with no stop reason: the run itself ends the CLI (its process could not be recorded).
  func killForRun() {
    lock.withLock { isKilledForRun = true }
    process.kill()
  }

  var wasKilledForRun: Bool { lock.withLock { isKilledForRun } }

  private var isKilledForRun = false

  private func record(_ reason: PlaybookStopReason) {
    lock.withLock {
      if storedReason == nil { storedReason = reason }
    }
  }
}
