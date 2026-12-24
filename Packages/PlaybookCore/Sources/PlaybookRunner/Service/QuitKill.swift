import CommandOSShell
import Darwin
import Foundation
import PlaybookCore

/// The quit's SIGKILL (plan §3.10, O2), sent from the main thread at once: the runner's own kill
/// waits for its 50 ms check, and Corc may exit before it comes. Only the recorded CLI — pid and
/// start time still matching — and its own group are signalled (`RunProcessReaper`'s live-leader rule).
enum QuitKill {
  /// The CLI still runs (present, not a zombie, the same process).
  static func isStillRunning(_ recorded: ProcessStartIdentity) -> Bool {
    recorded.isStillPresent && RunProcessReaper.isRunning(recorded.pid)
  }

  /// Returns whether a signal was sent.
  @discardableResult
  static func killNow(_ recorded: ProcessStartIdentity) -> Bool {
    guard let live = ProcessStartIdentity.read(pid: recorded.pid), live.isSameProcess(as: recorded) else { return false }
    if recorded.processGroupID == recorded.pid { killpg(recorded.pid, SIGKILL) }
    kill(recorded.pid, SIGKILL)
    return true
  }
}

extension PlaybookRunStore {
  /// Quit asked the run in flight to stop: its record says so before Corc exits, so the next
  /// launch's sweep ends it `stopped`, not `interrupted` (a failure). Read and written as one step;
  /// a run already ended or already asked keeps its record.
  func recordStopRequest(
    _ reason: PlaybookStopReason, for key: PlaybookKey, runID: String, holding lock: SchedulerLockHandle
  ) throws {
    try lock.write(in: folder) {
      guard var record = try record(for: key, runID: runID), record.isRunning, record.stopRequest == nil else { return }
      record.stopRequest = reason
      try save(record, holding: lock)
    }
  }
}
