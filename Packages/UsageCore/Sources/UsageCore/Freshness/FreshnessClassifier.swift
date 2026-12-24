import Foundation

/// The age limits behind the honesty states (plan §3, A5, S0 finding 2).
public struct FreshnessPolicy: Sendable, Equatable {
  /// The base poll interval.
  public let pollInterval: TimeInterval
  /// How old a Claude answer may already be when it arrives: every `claude` process on the account
  /// shares a usage snapshot and serves it for up to this long (60 s — S0 measured it, and it is
  /// the CLI's own constant).
  public let snapshotTTL: TimeInterval
  /// Past this age a reading is hidden, not shown stale (Q6).
  public let unavailableAfter: TimeInterval

  public init(pollInterval: TimeInterval = 300, snapshotTTL: TimeInterval = 60, unavailableAfter: TimeInterval = 3_600) {
    self.pollInterval = pollInterval
    self.snapshotTTL = snapshotTTL
    self.unavailableAfter = unavailableAfter
  }

  /// A live reading is fresh while its data is at most this old: two poll intervals (one missed
  /// poll is tolerated) plus the snapshot the CLI may have served.
  public var freshLimit: TimeInterval { 2 * pollInterval + snapshotTTL }

  /// When a reading's numbers are from — the one age rule behind the honesty states and the
  /// sidebar's "as of" / "updated". The provider's own fetch time wins when it reports one, but never
  /// makes data younger than its arrival (a skewed clock can put `as_of` in the future). Otherwise a
  /// CLI answer may be a snapshot up to `snapshotTTL` older than its arrival; a rollout event is
  /// dated by its own timestamp and needs no allowance.
  public func dataTime(of reading: UsageReading) -> Date {
    if let asOf = reading.dataAsOf { return min(asOf, reading.observedAt) }
    let allowance = reading.source == .rollout ? 0 : snapshotTTL
    return reading.observedAt.addingTimeInterval(-allowance)
  }
}

/// Decides which honesty state one account is in. Pure: the store calls it on every probe result,
/// on a timer, and on wake from sleep (A7: reclassify before the wake poll).
public enum FreshnessClassifier {
  public static let noReadingReason = "no reading yet"
  public static let tooOldReason = "no update for over an hour"

  /// `lastOutcome` is the newest probe result (or rollout fallback) for the account.
  public static func classify(
    isEnabled: Bool, lastOutcome: ProbeOutcome?, now: Date, policy: FreshnessPolicy
  ) -> UsageState {
    guard isEnabled else { return .off }
    switch lastOutcome {
    case nil:
      return .unavailable(reason: noReadingReason)
    case .unsupported:
      return .unsupported
    case .failure(let failure):
      return .unavailable(reason: failure.shortReason)
    case .reading(let reading):
      let age = dataAge(of: reading, now: now, policy: policy)
      if age > policy.unavailableAfter { return .unavailable(reason: tooOldReason) }
      // A replayed snapshot (failed fetch) or a rollout event is never current (A6, S0 finding 1).
      guard reading.source == .live, age <= policy.freshLimit else { return .stale(reading) }
      return .fresh(reading)
    }
  }

  /// How old the numbers themselves are (`FreshnessPolicy.dataTime`).
  static func dataAge(of reading: UsageReading, now: Date, policy: FreshnessPolicy) -> TimeInterval {
    now.timeIntervalSince(policy.dataTime(of: reading))
  }
}
