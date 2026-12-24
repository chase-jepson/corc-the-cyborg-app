import Foundation
import SessionAllocation

/// A set of made-up usage readings for a headed run (Debug ▸ Simulate Usage Reading). It applies on
/// READ over the real quota facts: a later real refresh keeps it, and nothing is written to disk. Each
/// entry replaces one window of one account and keeps the rest of that account's real reading. An
/// account with no real reading yet gets a reading with only that window. The type is inert; the app
/// holds one only in a Debug build.
public struct SimulatedUsageReadings: Sendable, Equatable {
  public enum Window: Sendable, Hashable, CaseIterable {
    case fiveHour
    case weekly
  }

  /// How far ahead a simulated window resets.
  public static let fiveHourResetOffset: TimeInterval = 60 * 60
  public static let weeklyResetOffset: TimeInterval = 3 * 24 * 60 * 60

  private struct Key: Sendable, Hashable {
    let subscription: Subscription
    let window: Window
  }

  private let percents: [Key: Double]

  public init() { percents = [:] }
  private init(percents: [Key: Double]) { self.percents = percents }

  public var isEmpty: Bool { percents.isEmpty }

  /// A copy with `window` of `subscription` at `percent` (0…100).
  public func setting(_ window: Window, of subscription: Subscription, toPercent percent: Double) -> Self {
    var next = percents
    next[Key(subscription: subscription, window: window)] = percent
    return Self(percents: next)
  }

  /// `quotas` with every simulated window applied; accounts and windows with no entry stay as they are.
  public func applied(to quotas: [Subscription: MappedQuota], accounts: [Subscription], now: Date)
    -> [Subscription: MappedQuota]
  {
    guard !isEmpty else { return quotas }
    var result = quotas
    for subscription in accounts {
      let fiveHour = percents[Key(subscription: subscription, window: .fiveHour)]
      let weekly = percents[Key(subscription: subscription, window: .weekly)]
      guard fiveHour != nil || weekly != nil else { continue }
      result[subscription] = Self.merged(
        quotas[subscription], subscription: subscription, fiveHourPercent: fiveHour, weeklyPercent: weekly, now: now)
    }
    return result
  }

  private static func merged(
    _ real: MappedQuota?, subscription: Subscription, fiveHourPercent: Double?, weeklyPercent: Double?, now: Date
  ) -> MappedQuota {
    let facts = real?.facts
    let fiveHourFraction = fiveHourPercent.map(fraction) ?? facts?.fiveHourFraction ?? 0
    let weeklyFraction = weeklyPercent.map(fraction) ?? facts?.weeklyFraction ?? 0
    let resets = QuotaResets(
      fiveHourReset: fiveHourPercent == nil ? facts?.resets.fiveHourReset : now.addingTimeInterval(fiveHourResetOffset),
      weeklyReset: weeklyPercent == nil ? facts?.resets.weeklyReset : now.addingTimeInterval(weeklyResetOffset))
    let merged = QuotaFacts(
      subscription: subscription, fiveHourFraction: fiveHourFraction, weeklyFraction: weeklyFraction,
      perModelFraction: facts?.perModelFraction ?? [:], resets: resets, freshness: .exact, observedAt: now,
      hasActiveSession: facts?.hasActiveSession ?? false)
    return MappedQuota(
      facts: merged, hasFiveHourWindow: fiveHourPercent != nil || real?.hasFiveHourWindow == true,
      hasWeeklyWindow: weeklyPercent != nil || real?.hasWeeklyWindow == true,
      modelBucketWindows: real?.modelBucketWindows ?? [:])
  }

  private static func fraction(_ percent: Double) -> Double {
    percent.isFinite ? min(max(percent / 100, 0), 1) : 0
  }
}
