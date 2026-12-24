import Foundation
import PlaybookCore
import SessionAllocation

/// The app's live usage, as the spend guard and the mid-run stop read it (plan §3.8, §3.9). The app
/// adapts its `UsageStore` (off until Chase turns it on); tests pass a fake.
@MainActor
public protocol PlaybookUsageSource: AnyObject, Sendable {
  var isUsageOn: Bool { get }
  /// `MappedQuota.launchQuota` per account; only a fresh reading is `.exact`.
  var quotas: [Subscription: LaunchQuota] { get }
  /// Joins a running probe, else polls; returns when the probes finish.
  func refresh() async
}

/// One look at usage.
public struct PlaybookUsageReading: Equatable, Sendable {
  public let isUsageOn: Bool
  public let quotas: [Subscription: LaunchQuota]

  public init(isUsageOn: Bool, quotas: [Subscription: LaunchQuota]) {
    self.isUsageOn = isUsageOn
    self.quotas = quotas
  }
}

extension PlaybookUsageSource {
  /// A scheduled decision refreshes first (plan §3.8: `refresh()` before the guard reads); the mid-run
  /// check and the Run Now preview read what is there.
  func reading(refreshing: Bool) async -> PlaybookUsageReading {
    if refreshing { await refresh() }
    return PlaybookUsageReading(isUsageOn: isUsageOn, quotas: isUsageOn ? quotas : [:])
  }
}

/// A9: a scheduled run in flight stops when its account's 5-hour window reaches the stop line. When
/// usage is unknown it runs on to its time limit (PB-b, Chase 2026-10-01), unless
/// `PlaybookServiceTunables.stopsMidRunWhenUsageUnknown` says stop. Run Now never stops for usage.
public enum MidRunUsageStop {
  public static func shouldStop(
    trigger: RunTrigger, account: Subscription?, reading: PlaybookUsageReading,
    stopsWhenUnknown: Bool = PlaybookServiceTunables.stopsMidRunWhenUsageUnknown
  ) -> Bool {
    guard trigger == .scheduled, let account else { return false }
    let quota = reading.isUsageOn ? reading.quotas[account] : nil
    if SpendGuard.shouldStopMidRun(trigger: trigger, quota: quota) { return true }
    return stopsWhenUnknown && isUnknown(quota)
  }

  /// Unknown: usage off, no reading for the account, a reading that is not fresh (stale or unknown),
  /// or a broken number. An exact reading of an account that has no 5-hour window is known: its
  /// weekly window is the one it has (review L1).
  static func isUnknown(_ quota: LaunchQuota?) -> Bool {
    guard let quota, quota.facts.freshness == .exact else { return true }
    let numbers =
      (quota.hasFiveHourWindow ? [quota.facts.fiveHourFraction] : [])
      + (quota.hasWeeklyWindow ? [quota.facts.weeklyFraction] : [])
    return numbers.isEmpty || !numbers.allSatisfy(\.isFinite)
  }
}
