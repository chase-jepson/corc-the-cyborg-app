import Foundation
import SessionAllocation

/// Turns one account's usage into SessionAllocation's `SignInSignal` (plan §5.2, A6). Only the typed
/// `UsageFailure` counts, never the reason text. Anything unclear is `unknown`, which moves nothing.
public enum ReadinessSignalMapper {
  /// - usage off, no account, no reading yet, a reading over an hour old → `unknown`
  /// - a fresh or stale reading → `signedIn`, except Claude's replayed snapshot (`fallbackSnapshot`):
  ///   the CLI serves it when the fetch failed on a 429 OR a rejected sign-in, so it proves nothing
  ///   about the sign-in now → `unknown`
  /// - `notSignedIn` → `noSubscriptionSignIn`, NEVER `signedOut`: an API-key-only login looks the same
  /// - `unsupported` (no plan limits) → `unknown`, until PP0 shows what it means
  /// - every other failure → `unknown`
  public static func signal(for account: AccountUsage?) -> SignInSignal {
    guard let account else { return .unknown }
    switch account.state {
    case .off, .unsupported:
      return .unknown
    case .fresh(let reading), .stale(let reading):
      return reading.source == .fallbackSnapshot ? .unknown : .signedIn
    case .unavailable:
      return account.failure == .notSignedIn ? .noSubscriptionSignIn : .unknown
    }
  }

  /// When usage's answer in `signal(for:)` is from, for readiness to weigh against the sign-in check's
  /// time (review-pp5 LOW-1). nil when the signal is unknown — an unknown answer has no time to weigh.
  /// - a reading: when its numbers are from (`policy.dataTime`), not when it arrived. A Claude answer
  ///   can be a snapshot shared across `claude` processes, up to `snapshotTTL` older than its arrival,
  ///   so a "signed out" the check saw meanwhile is not hidden by a reading from before it (LOW-A).
  /// - a "not signed in": when its probe finished.
  public static func signalDate(for account: AccountUsage?, policy: FreshnessPolicy) -> Date? {
    guard let account, signal(for: account) != .unknown else { return nil }
    switch account.state {
    case .fresh(let reading), .stale(let reading):
      return policy.dataTime(of: reading)
    case .off, .unsupported, .unavailable:
      return account.outcomeAt
    }
  }
}
