import Foundation

/// A deadline clock a test moves by hand.
final class ManualClock: @unchecked Sendable {
  private let lock = NSLock()
  private var seconds: TimeInterval = 0

  func set(_ value: TimeInterval) { lock.withLock { seconds = value } }
  func now() -> TimeInterval { lock.withLock { seconds } }
}
