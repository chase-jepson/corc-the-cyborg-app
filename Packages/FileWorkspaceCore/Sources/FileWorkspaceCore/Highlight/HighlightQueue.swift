import Foundation
import os

/// One serial dispatch queue per `HighlightScheduler`, where highlighting runs instead of on Swift's
/// cooperative thread pool. A highlight can take a second or more and can't be interrupted. On the
/// pool it would hold a thread other tasks need, and same-theme calls would pile up there waiting on
/// JavaScriptCore's lock. Here they wait in line on one thread, and a job whose task was cancelled
/// while it waited is skipped, not run.
public final class HighlightQueue: @unchecked Sendable {
  private let queue: DispatchQueue
  private let key = DispatchSpecificKey<Bool>()
  private let onEnqueue: @Sendable () -> Void

  public convenience init() {
    self.init(onEnqueue: {})
  }

  /// `onEnqueue` runs after each job is queued, so a test can tell it is waiting in line.
  init(onEnqueue: @escaping @Sendable () -> Void) {
    queue = DispatchQueue(label: "FileWorkspaceCore.HighlightQueue", qos: .userInitiated)
    self.onEnqueue = onEnqueue
    queue.setSpecific(key: key, value: true)
  }

  /// Whether the caller is running on this queue.
  var isCurrent: Bool {
    DispatchQueue.getSpecific(key: key) == true
  }

  /// Runs `work` on the queue and returns its result, or nil without running it when the calling
  /// task is cancelled before the queue reaches the job.
  func run<Result>(_ work: @escaping @Sendable () -> sending Result) async -> sending Result? {
    let isCancelled = OSAllocatedUnfairLock(initialState: false)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Result?, Never>) in
        queue.async {
          continuation.resume(returning: isCancelled.withLock { $0 } ? nil : work())
        }
        onEnqueue()
      }
    } onCancel: {
      isCancelled.withLock { $0 = true }
    }
  }
}
