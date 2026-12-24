import Foundation

/// Blocking work a synchronous caller waits for only so long (review-i1a LOW-2). The work runs on a
/// thread of its own — a read on a stale network mount blocks that thread, never the caller's for longer
/// than `timeout` — and a late result is dropped when it finally comes.
public enum BoundedWork {
  /// `work`'s result, or nil when it took longer than `timeout`.
  public static func run<Value: Sendable>(timeout: TimeInterval, _ work: @escaping @Sendable () -> Value) -> Value? {
    let result = Box<Value>()
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      result.set(work())
      done.signal()
    }
    guard done.wait(timeout: .now() + timeout) == .success else { return nil }
    return result.value
  }

  /// `work`'s result, or nil when it took longer than `seconds` (lane-mark12 item 1). The work runs on a task of its own, and a late result is dropped when it finally comes; the
  /// caller never waits past `seconds`. Each call that times out leaves that one task to finish on its own.
  public static func within<Value: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> Value) async -> Value? {
    let first = First<Value>()
    let worker = Task { first.resolve(await work()) }
    let timer = Task {
      try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
      first.resolve(nil)
    }
    let value = await first.wait()
    timer.cancel()
    _ = worker
    return value
  }

  /// The first answer of two racers; a later one is dropped.
  private final class First<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Value??
    private var waiter: CheckedContinuation<Value?, Never>?

    func resolve(_ value: Value?) {
      let resumed: CheckedContinuation<Value?, Never>? = lock.withLock {
        guard answer == nil else { return nil }
        answer = .some(value)
        defer { waiter = nil }
        return waiter
      }
      resumed?.resume(returning: value)
    }

    func wait() async -> Value? {
      await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
        let ready: Value?? = lock.withLock {
          if let answer { return answer }
          waiter = continuation
          return nil
        }
        if let ready { continuation.resume(returning: ready) }
      }
    }
  }

  private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var value: Value? { lock.withLock { stored } }

    func set(_ value: Value) {
      lock.withLock { stored = value }
    }
  }
}
