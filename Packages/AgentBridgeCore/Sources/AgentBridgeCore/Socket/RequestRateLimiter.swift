import AgentStateCore
import Foundation

/// A token bucket per agent generation for bridge calls: `burst` calls at once, then one every
/// `refillInterval`. An agent stuck in a tool loop gets "Too many Corc requests" instead of the
/// app's attention. Message limits themselves — 30 sends an hour, the hop cap — are the ledger's (S2).
public final class RequestRateLimiter: @unchecked Sendable {
  public static let defaultBurst = 20
  public static let defaultRefillInterval: TimeInterval = 1

  private let burst: Double
  private let refillInterval: TimeInterval
  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var buckets: [AgentRef: (tokens: Double, at: Date)] = [:]

  public init(
    burst: Int = RequestRateLimiter.defaultBurst, refillInterval: TimeInterval = RequestRateLimiter.defaultRefillInterval,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.burst = Double(max(1, burst))
    self.refillInterval = max(0.001, refillInterval)
    self.now = now
  }

  /// Takes one token for `agent`; false when its bucket is empty.
  public func admit(_ agent: AgentRef) -> Bool {
    lock.withLock {
      let time = now()
      let bucket = buckets[agent] ?? (burst, time)
      let refilled = min(burst, bucket.tokens + max(0, time.timeIntervalSince(bucket.at)) / refillInterval)
      guard refilled >= 1 else {
        buckets[agent] = (refilled, time)
        return false
      }
      buckets[agent] = (refilled - 1, time)
      return true
    }
  }
}
