import Foundation

/// Stops one rotation run from outside: predecessor activity (A9), a limit hit (A16) or Cancel. The
/// first reason wins; waiting arms of a `race` return at once. Lock-based so a cancellation handler
/// can resume a waiter synchronously.
final class RotationInterruption: @unchecked Sendable {
  private let lock = NSLock()
  private var firedReason: RotationRollback?
  private var waiters: [UUID: CheckedContinuation<RotationRollback?, Never>] = [:]

  var reason: RotationRollback? { lock.withLock { firedReason } }

  func fire(_ reason: RotationRollback) {
    let resumed: [CheckedContinuation<RotationRollback?, Never>] = lock.withLock {
      guard firedReason == nil else { return [] }
      firedReason = reason
      defer { waiters = [:] }
      return Array(waiters.values)
    }
    resumed.forEach { $0.resume(returning: reason) }
  }

  /// The reason once fired; nil if the waiting task is cancelled first.
  func wait() async -> RotationRollback? {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<RotationRollback?, Never>) in
        let immediate: RotationRollback?? = lock.withLock {
          if let firedReason { return .some(firedReason) }
          if Task.isCancelled { return .some(nil) }
          waiters[id] = continuation
          return nil
        }
        if let immediate { continuation.resume(returning: immediate) }
      }
    } onCancel: {
      let continuation = lock.withLock { waiters.removeValue(forKey: id) }
      continuation?.resume(returning: nil)
    }
  }
}

/// One value, handed over once. `wait` returns it, or nil when the waiting task is cancelled first: a
/// `race` can then end a wait on work that can't be cancelled — a stuck process read — at its deadline,
/// and the work finishes on its own (review-f3a L6).
final class OneShot<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value?
  private var waiters: [UUID: CheckedContinuation<Value?, Never>] = [:]

  /// The first value wins; a later one is dropped.
  func resolve(_ newValue: Value) {
    let resumed: [CheckedContinuation<Value?, Never>] = lock.withLock {
      guard value == nil else { return [] }
      value = newValue
      defer { waiters = [:] }
      return Array(waiters.values)
    }
    resumed.forEach { $0.resume(returning: newValue) }
  }

  /// The value, if it came; nil while none has, without waiting.
  var current: Value? { lock.withLock { value } }

  func wait() async -> Value? {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
        let immediate: Value?? = lock.withLock {
          if let value { return .some(value) }
          if Task.isCancelled { return .some(nil) }
          waiters[id] = continuation
          return nil
        }
        if let immediate { continuation.resume(returning: immediate) }
      }
    } onCancel: {
      let continuation = lock.withLock { waiters.removeValue(forKey: id) }
      continuation?.resume(returning: nil)
    }
  }
}

/// The first of: the operation's result, the deadline, an interruption.
enum RaceOutcome<Value: Sendable>: Sendable {
  case value(Value)
  case failed(any Error)
  case deadline
  case interrupted(RotationRollback)
}

/// Runs `operation` against `deadline` and `interruption`; the losers are cancelled. Use it only for
/// waits: an operation that starts something (a launch, a write) must never be cancelled half-way.
func race<Value: Sendable>(
  deadline: Date,
  clock: any RotationClock,
  interruption: RotationInterruption,
  _ operation: @escaping @Sendable () async throws -> Value
) async -> RaceOutcome<Value> {
  await withTaskGroup(of: RaceOutcome<Value>?.self) { group in
    group.addTask {
      do { return .value(try await operation()) } catch { return Task.isCancelled ? nil : .failed(error) }
    }
    group.addTask {
      guard let reason = await interruption.wait() else { return nil }
      return .interrupted(reason)
    }
    group.addTask {
      do {
        try await clock.sleep(until: deadline)
        return .deadline
      } catch {
        return nil
      }
    }
    var outcome: RaceOutcome<Value>?
    while outcome == nil, let next = await group.next() {
      outcome = next
    }
    group.cancelAll()
    return outcome ?? .interrupted(.cancelled)
  }
}
