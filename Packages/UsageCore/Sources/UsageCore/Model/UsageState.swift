import Foundation

/// What the usage view may honestly show for one account (plan §3 honesty states).
public enum UsageState: Sendable, Equatable {
  /// Chase has not turned usage on, or turned it off (A8).
  case off
  /// A live reading recent enough to show as current.
  case fresh(UsageReading)
  /// A reading too old to be current. Shown greyed with "as of <time>", never styled as current.
  case stale(UsageReading)
  /// No reading may be shown. Numbers are hidden (Q6).
  case unavailable(reason: String)
  /// The provider reports no plan limits for this account.
  case unsupported

  /// The numbers the view may display. nil for every state that must hide them — so a row model
  /// built from this can never carry percentages for an unavailable account.
  public var displayableReading: UsageReading? {
    switch self {
    case .fresh(let reading), .stale(let reading): reading
    case .off, .unavailable, .unsupported: nil
    }
  }
}
