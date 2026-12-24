import Foundation

@testable import OrchestrationCore

/// Seconds the test moves by hand, for `LaunchLookupCache`'s clock.
final class LookupClock: @unchecked Sendable {
  private let lock = NSLock()
  private var seconds: TimeInterval = 1_000

  var now: TimeInterval { lock.withLock { seconds } }

  func advance(_ by: TimeInterval) { lock.withLock { seconds += by } }
}

/// Background reads that wait until the test runs them, in order.
final class DeferredReads: @unchecked Sendable {
  private let lock = NSLock()
  private var pending: [@Sendable () -> Void] = []

  func start(_ body: @escaping @Sendable () -> Void) { lock.withLock { pending.append(body) } }

  func runAll() {
    let bodies = lock.withLock {
      defer { pending.removeAll() }
      return pending
    }
    bodies.forEach { $0() }
  }
}

/// A user's config file, as a value the test changes.
final class UserConfig<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Value

  init(_ value: Value) { current = value }

  var value: Value {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }
}
