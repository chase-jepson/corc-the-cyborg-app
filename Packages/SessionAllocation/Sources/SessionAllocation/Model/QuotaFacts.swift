import Foundation

/// How trustworthy a subscription's quota reading is — the same honesty discipline as the rotation
/// confidence ladder (a reading is never dressed up as more certain than it is). Distinct values
/// because quota data is either read or not: there is no "estimated" middle for a usage ledger.
public enum QuotaFreshness: String, Codable, Sendable, Equatable {
  /// Read directly from the provider within the freshness horizon.
  case exact
  /// A last-good reading older than the freshness horizon — usable, but flagged.
  case stale
  /// No usable reading. Fail closed: never send work to a resource whose limit we cannot see.
  case unknown
}

/// When a subscription's windows next reset. Optional — a missing reset time is simply unknown.
public struct QuotaResets: Codable, Sendable, Equatable {
  public let fiveHourReset: Date?
  public let weeklyReset: Date?

  public init(fiveHourReset: Date? = nil, weeklyReset: Date? = nil) {
    self.fiveHourReset = fiveHourReset
    self.weeklyReset = weeklyReset
  }

  public static let none = QuotaResets()
}

/// The four tracked quota dimensions for one subscription, plus a freshness stamp and the active-work
/// signal the never-interrupt rule reads. Fractions are 0.0...1.0 CONSUMED (1.0 = exhausted).
public struct QuotaFacts: Sendable, Equatable {
  public let subscription: Subscription
  public let fiveHourFraction: Double
  public let weeklyFraction: Double
  /// Per-model consumed fraction, e.g. ["opus": 0.8]. A model absent here is treated as unconstrained.
  public let perModelFraction: [String: Double]
  public let resets: QuotaResets
  public let freshness: QuotaFreshness
  public let observedAt: Date
  /// True while a session is actively running on this subscription (never-interrupt input).
  public let hasActiveSession: Bool

  public init(
    subscription: Subscription,
    fiveHourFraction: Double,
    weeklyFraction: Double,
    perModelFraction: [String: Double] = [:],
    resets: QuotaResets = .none,
    freshness: QuotaFreshness,
    observedAt: Date = Date(),
    hasActiveSession: Bool = false
  ) {
    self.subscription = subscription
    self.fiveHourFraction = fiveHourFraction
    self.weeklyFraction = weeklyFraction
    self.perModelFraction = perModelFraction
    self.resets = resets
    self.freshness = freshness
    self.observedAt = observedAt
    self.hasActiveSession = hasActiveSession
  }

  /// Classify freshness the same way the rotation ladder does: no reading → `.unknown`; a reading
  /// older than the horizon → `.stale`; otherwise `.exact`. Used by a (future) live reader to stamp
  /// facts honestly; the allocator then trusts the stamp.
  public static func classifyFreshness(
    hasReading: Bool, observedAt: Date, now: Date, horizon: TimeInterval = 60
  ) -> QuotaFreshness {
    guard hasReading else { return .unknown }
    return now.timeIntervalSince(observedAt) > horizon ? .stale : .exact
  }
}
