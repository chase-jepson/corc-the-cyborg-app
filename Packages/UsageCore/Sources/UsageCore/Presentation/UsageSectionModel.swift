import Foundation

/// The Usage section as a whole (plan §3, S3.1/S3.2), in the toolbar's Usage popover: the single
/// "Show usage" button while usage is off, else one row per account the store reports (never a fixed
/// two).
public struct UsageSectionModel: Sendable, Equatable {
  public enum Content: Sendable, Equatable {
    /// Usage is off: show only "Show usage".
    case off
    /// Usage is on, but this Mac has no agent accounts.
    case noAccounts
    case rows([UsageRowModel])
  }

  public let content: Content
  /// A probe is running for some account: the Refresh button shows busy.
  public let isRefreshing: Bool

  public init(
    isEnabled: Bool, accounts: [AccountUsage], now: Date, timeZone: TimeZone = .current,
    policy: FreshnessPolicy = FreshnessPolicy()
  ) {
    guard isEnabled else {
      content = .off
      isRefreshing = false
      return
    }
    content =
      accounts.isEmpty
      ? .noAccounts
      : .rows(accounts.map { UsageRowModel(account: $0, now: now, timeZone: timeZone, policy: policy) })
    isRefreshing = accounts.contains { $0.isRefreshing }
  }
}
