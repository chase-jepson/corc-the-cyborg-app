import Foundation

/// The usage window a limit hit names (plan §3.10). Claude's `rateLimitType` (`five_hour`,
/// `seven_day`, `seven_day_opus`) and Codex's `rate_limits` windows map onto these.
public enum UsageLimitWindow: Codable, Sendable, Hashable {
  case fiveHour
  case weekly
  /// A model's own bucket, by the name the usage reading keys it ("opus", "fable").
  case modelBucket(String)
  /// The CLI said "limit" but not which window.
  case unknown

  /// The window as a banner names it: "5-hour", "weekly", "Opus", "usage".
  public var label: String {
    switch self {
    case .fiveHour: "5-hour"
    case .weekly: "weekly"
    case .modelBucket(let name): name.prefix(1).uppercased() + name.dropFirst()
    case .unknown: "usage"
    }
  }
}

/// A running session hit a usage limit (plan §3.10). S1 builds it from the session's own file
/// (`StopFailure` / `rate_limit_info`, Codex `usage_limit_exceeded`); this package only decides what
/// to do about it. `resetsAt` is the CLI's own reset time — never a guess.
public struct UsageLimitHit: Codable, Sendable, Equatable {
  /// The account the blocked session runs on.
  public let subscription: Subscription
  public let window: UsageLimitWindow
  /// When the window resets, as the CLI reported it; nil when it did not say.
  public let resetsAt: Date?
  /// When Corc saw the hit.
  public let observedAt: Date

  public init(subscription: Subscription, window: UsageLimitWindow, resetsAt: Date?, observedAt: Date) {
    self.subscription = subscription
    self.window = window
    self.resetsAt = resetsAt
    self.observedAt = observedAt
  }

  /// The reset, when it is still ahead of the hit. A reset at or before the hit says nothing about
  /// when the window opens again: it counts as unknown, for typing and for the banner.
  var upcomingReset: Date? {
    resetsAt.flatMap { $0 > observedAt ? $0 : nil }
  }
}

/// What a limit decision calls an account: the provider alone while it is the only account of that
/// provider on this Mac ("Codex"), else the provider and workspace ("Codex Work"), as R23 does. Public for
/// failover's identity banner (core-three F5), which names the account the same way.
public enum AccountName {
  public static func of(_ subscription: Subscription, among accounts: [Subscription]) -> String {
    let provider = subscription.provider.rawValue.capitalized
    let siblings = accounts.filter { $0.provider == subscription.provider && $0 != subscription }
    return siblings.isEmpty ? provider : "\(provider) \(subscription.workspace.displayName)"
  }
}

/// A consumed fraction as a whole percent, 0…100, rounded down like the usage sidebar and launch
/// advice, so a banner and the sidebar agree.
enum UsagePercent {
  static func whole(_ fraction: Double) -> Int {
    Int((min(max(fraction, 0), 1) * 100 + 1e-9).rounded(.down))
  }
}
