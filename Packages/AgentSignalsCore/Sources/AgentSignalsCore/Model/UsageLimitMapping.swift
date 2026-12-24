import Foundation
import SessionAllocation

// SessionAllocation owns the limit-hit model (`UsageLimitHit`, `UsageLimitWindow`; corc3 ruling,
// S4). These internal helpers map each CLI's own words onto it. The reset time is set only when the
// CLI's record carries it — never parsed from reply text, never guessed from a window length.

extension UsageLimitWindow {
  /// Claude `apiErrorParams.rate_limit_info.rateLimitType`: `five_hour`, `seven_day`,
  /// `seven_day_<model>`.
  init(claudeRateLimitType raw: String?) {
    switch raw {
    case "five_hour": self = .fiveHour
    case "seven_day": self = .weekly
    case let value? where value.hasPrefix("seven_day_"): self = .modelBucket(String(value.dropFirst("seven_day_".count)))
    default: self = .unknown
    }
  }

  /// A Codex window by its length: up to a day is the short (5-hour) window, longer is weekly (the
  /// same rule as UsageCore's `CodexWindowPlacement`).
  init(codexWindowMinutes minutes: Int?) {
    guard let minutes else { self = .unknown; return }
    self = minutes <= 24 * 60 ? .fiveHour : .weekly
  }
}

extension UsageLimitHit {
  /// This hit with an unknown window or reset time filled from `other`, a later report of the same
  /// hit on the same account (a Claude `StopFailure` knows no reset time; the transcript's
  /// API-error record does).
  func filling(from other: UsageLimitHit) -> UsageLimitHit {
    guard other.subscription == subscription else { return self }
    return UsageLimitHit(
      subscription: subscription, window: window == .unknown ? other.window : window,
      resetsAt: resetsAt ?? other.resetsAt, observedAt: observedAt)
  }
}

extension Provider {
  /// "Claude", "Codex".
  var signalName: String { rawValue.capitalized }
}
