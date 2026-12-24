import Foundation
import SessionAllocation

/// A bar's colour. `muted` is a stale reading: greyed whatever its level, never styled as current.
public enum UsageTint: Sendable, Equatable {
  case normal
  case warning
  case critical
  case muted
}

/// One window's bar in a row: "5h 42% (2h10m)".
public struct UsageWindowCell: Sendable, Equatable {
  /// "5h" or "Week".
  public let label: String
  public let percentText: String
  /// Time to the window's reset, when the provider gave one.
  public let countdown: String?
  /// The bar's fill, 0…1.
  public let fraction: Double
  public let tint: UsageTint

  /// "42% (2h10m)", or "42%" with no reset time.
  public var valueText: String {
    countdown.map { "\(percentText) (\($0))" } ?? percentText
  }
}

/// What a row shows under its title: window bars, or one line of text in place of numbers.
public enum UsageRowContent: Sendable, Equatable {
  case windows([UsageWindowCell])
  case message(String)
}

/// One account's row in the Usage section (plan §3, S3.1). Built only from `AccountUsage`, so an
/// account whose state hides numbers (off, unavailable, unsupported) can never show any.
public struct UsageRowModel: Sendable, Equatable, Identifiable {
  public static let unsupportedText = "Usage not available for this plan"
  static let unavailablePrefix = "Usage unavailable — "

  public let subscription: Subscription
  /// "Claude · Personal".
  public let title: String
  public let content: UsageRowContent
  /// The numbers are old: shown greyed with `note`.
  public let isStale: Bool
  /// "as of 12:56" for a stale reading; nil otherwise.
  public let note: String?
  /// The hover lines: plan, per-model weekly buckets, "updated 12:56". Empty without numbers.
  public let detail: [String]
  public let isRefreshing: Bool

  public var id: String { subscription.label }

  /// The row on one line, e.g. `Claude · Personal   5h 42% (2h10m)   Week 61% (3d)` — the
  /// accessibility label.
  public var summary: String {
    let parts: [String]
    switch content {
    case .windows(let cells): parts = cells.map { "\($0.label) \($0.valueText)" } + (note.map { [$0] } ?? [])
    case .message(let text): parts = [text]
    }
    return ([title] + parts).joined(separator: "   ")
  }

  /// `policy` must match the store's, so "as of" follows the same age rule as the honesty state.
  public init(
    account: AccountUsage, now: Date, timeZone: TimeZone = .current, policy: FreshnessPolicy = FreshnessPolicy()
  ) {
    subscription = account.subscription
    title = UsageFormat.accountTitle(account.subscription)
    isRefreshing = account.isRefreshing
    guard let reading = account.state.displayableReading else {
      content = .message(Self.message(for: account.state, isRefreshing: account.isRefreshing))
      isStale = false
      note = nil
      detail = []
      return
    }
    let isStale = if case .stale = account.state { true } else { false }
    let cells = Self.cells(reading, quota: account.quota, isStale: isStale, now: now)
    let updated = UsageFormat.clockTime(policy.dataTime(of: reading), timeZone: timeZone)
    self.isStale = isStale
    content = cells.isEmpty ? .message("No usage limits reported") : .windows(cells)
    note = isStale ? "as of \(updated)" : nil
    detail = Self.detail(reading, updated: updated, now: now)
  }

  /// Only the windows the reading has — `MappedQuota`'s flags. A Codex Pro plan has no 5h window;
  /// it shows no 5h bar at all, never a blank or 0 % one (risk 6).
  private static func cells(_ reading: UsageReading, quota: MappedQuota, isStale: Bool, now: Date)
    -> [UsageWindowCell]
  {
    var windows: [(String, UsageWindow)] = []
    if quota.hasFiveHourWindow, let fiveHour = reading.fiveHour { windows.append(("5h", fiveHour)) }
    if quota.hasWeeklyWindow, let weekly = reading.weekly { windows.append(("Week", weekly)) }
    return windows.map { label, window in
      UsageWindowCell(
        label: label,
        percentText: UsageFormat.percent(window.usedPercent),
        countdown: UsageFormat.countdown(to: window.resetsAt, now: now),
        fraction: UsageFormat.fraction(window.usedPercent),
        tint: isStale ? .muted : tint(UsageLevel(usedPercent: window.usedPercent)))
    }
  }

  private static func tint(_ level: UsageLevel) -> UsageTint {
    switch level {
    case .normal: .normal
    case .warning: .warning
    case .critical: .critical
    }
  }

  /// "Plan: Max", "Fable weekly 0% (3d)", …, "updated 12:56".
  private static func detail(_ reading: UsageReading, updated: String, now: Date) -> [String] {
    let plan = UsageFormat.planName(reading.plan).map { ["Plan: \($0)"] } ?? []
    let models = reading.perModel.sorted { $0.key < $1.key }.map { name, window in
      let line = "\(UsageFormat.modelName(name)) \(UsageFormat.bucketWindowName(minutes: window.windowMinutes)) "
        + UsageFormat.percent(window.usedPercent)
      return UsageFormat.countdown(to: window.resetsAt, now: now).map { "\(line) (\($0))" } ?? line
    }
    return plan + models + ["updated \(updated)"]
  }

  /// While the first probe runs there is no reading yet, and no failure either: say it is checking.
  private static func message(for state: UsageState, isRefreshing: Bool) -> String {
    switch state {
    case .unavailable(let reason) where isRefreshing && reason == FreshnessClassifier.noReadingReason:
      "Checking usage…"
    case .unavailable(let reason): unavailablePrefix + reason
    case .unsupported: unsupportedText
    case .off, .fresh, .stale: "Usage is off"
    }
  }
}
