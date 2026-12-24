import Foundation
import SessionAllocation

/// Which account a run uses (plan §3.8). Candidates are this Mac's accounts (`AgentToolchain.accounts`
/// in the app), never a fixed four.
public enum PlaybookAccountChooser {
  /// `auto`: the provider's accounts on this Mac. A named account: that one, when this Mac has it.
  public static func candidates(
    for account: PlaybookAccount, provider: Provider, accounts: [Subscription]
  ) -> [Subscription] {
    let providers = accounts.filter { $0.provider == provider }
    switch account {
    case .auto: return providers
    case .named(let workspace): return providers.filter { $0.workspace == workspace }
    }
  }

  /// `Allocator`'s pick among accounts that passed the guard: most 5-hour headroom, personal first.
  /// Only `.exact` facts go in.
  static func allocatorPick(among accounts: [Subscription], quotas: [Subscription: LaunchQuota]) -> Subscription? {
    let facts = accounts.compactMap { quotas[$0]?.facts }.filter { $0.freshness == .exact }
    guard case .allocated(let decision) = Allocator().allocate(task: AllocationTask(role: "playbook"), facts: facts)
    else { return nil }
    return decision.subscription
  }

  /// Run Now (§3.8): the same pick when exact facts exist; with none, the named account, or the
  /// provider's personal account for `auto` (else its first). Never blocked by usage.
  public static func runNowAccount(
    for account: PlaybookAccount, provider: Provider, accounts: [Subscription], quotas: [Subscription: LaunchQuota]
  ) -> Subscription? {
    let candidates = candidates(for: account, provider: provider, accounts: accounts)
    return allocatorPick(among: candidates, quotas: quotas)
      ?? candidates.first { $0.workspace == .personal }
      ?? candidates.first
  }
}
