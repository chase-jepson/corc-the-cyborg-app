import Foundation
import SessionAllocation

/// `QuotaFacts` plus what `QuotaFacts` cannot say: which windows the reading actually had, and how
/// long each model bucket's window is. A Codex Pro plan has no 5-hour window; its 0 five-hour
/// fraction means "no limit", not "0 % used" (risk 6). A reading without a weekly window is
/// `.unknown` — its 0 weekly fraction is no number.
public struct MappedQuota: Sendable, Equatable {
  public let facts: QuotaFacts
  public let hasFiveHourWindow: Bool
  public let hasWeeklyWindow: Bool
  /// Each model bucket's window name ("weekly", "5h"), for the buckets whose length the provider
  /// reported (`UsageFormat.bucketWindowNames`).
  public let modelBucketWindows: [String: String]

  /// What launch advice reads for this account.
  public var launchQuota: LaunchQuota {
    LaunchQuota(
      facts: facts, hasFiveHourWindow: hasFiveHourWindow, hasWeeklyWindow: hasWeeklyWindow,
      modelBucketWindows: modelBucketWindows)
  }
}

/// Maps a usage state into SessionAllocation's quota model (plan §4): fraction = percent / 100;
/// `fresh` → `.exact`, `stale` → `.stale`, anything else → `.unknown` with no numbers.
public enum QuotaFactsMapper {
  public static func map(
    _ state: UsageState, subscription: Subscription, now: Date, hasActiveSession: Bool = false
  ) -> MappedQuota {
    let freshness: QuotaFreshness
    switch state {
    case .fresh: freshness = .exact
    case .stale: freshness = .stale
    case .off, .unavailable, .unsupported: freshness = .unknown
    }
    guard let reading = state.displayableReading else {
      let facts = QuotaFacts(
        subscription: subscription, fiveHourFraction: 0, weeklyFraction: 0, freshness: freshness,
        observedAt: now, hasActiveSession: hasActiveSession)
      return MappedQuota(facts: facts, hasFiveHourWindow: false, hasWeeklyWindow: false, modelBucketWindows: [:])
    }
    // Every plan reports a weekly window. Without one the weekly fraction is unknown, and a 0 there
    // must not read as headroom: fail closed for the whole account. A NaN or infinite percent is no
    // number either — clamped, +inf would read "at limit" and −inf "0 % used".
    let windows = [reading.fiveHour, reading.weekly].compactMap { $0 } + Array(reading.perModel.values)
    let isReadable = reading.weekly != nil && windows.allSatisfy(\.usedPercent.isFinite)
    let trusted = isReadable ? freshness : QuotaFreshness.unknown
    let facts = QuotaFacts(
      subscription: subscription,
      fiveHourFraction: fraction(reading.fiveHour),
      weeklyFraction: fraction(reading.weekly),
      perModelFraction: reading.perModel.mapValues { fraction($0) },
      resets: QuotaResets(fiveHourReset: reading.fiveHour?.resetsAt, weeklyReset: reading.weekly?.resetsAt),
      freshness: trusted,
      observedAt: reading.observedAt,
      hasActiveSession: hasActiveSession)
    return MappedQuota(
      facts: facts, hasFiveHourWindow: reading.fiveHour != nil, hasWeeklyWindow: reading.weekly != nil,
      modelBucketWindows: UsageFormat.bucketWindowNames(reading.perModel))
  }

  /// Consumed fraction clamped to 0…1. A missing window is 0; `MappedQuota` says whether it existed.
  /// A non-finite percent is 0 too — the account is `.unknown` then, so no NaN reaches the facts.
  static func fraction(_ window: UsageWindow?) -> Double {
    guard let window, window.usedPercent.isFinite else { return 0 }
    return min(max(window.usedPercent / 100, 0), 1)
  }
}
