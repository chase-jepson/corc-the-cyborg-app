import Foundation
import SessionAllocation

extension AgentToolchain {
  /// Readiness facts (plan §5.2) for every account in `lookedFor` — the accounts Corc looks for,
  /// found or not. Not `accounts`: that list drops a missing folder, and a deleted `~/.codex` then read
  /// "unknown" and was offered as the other provider (R3). Here it reads `noAccount`.
  /// - Parameters:
  ///   - usage: what usage says about each account (UsageCore's `ReadinessSignalMapper`).
  ///   - usageAt: when usage learned it; nil when not known.
  ///   - signInCheck: what the newest sign-in check says (PP5, UsageCore's `SignInMonitor`).
  ///   - signInCheckAt: when that check answered; nil when not known. With both dates, the newer of
  ///     two disagreeing answers counts (`AccountReadinessFacts.weighedSignals`).
  public func readinessFacts(
    lookedFor: [Subscription], usage: (Subscription) -> SignInSignal,
    usageAt: (Subscription) -> Date? = { _ in nil }, signInCheck: (Subscription) -> SignInSignal,
    signInCheckAt: (Subscription) -> Date? = { _ in nil }
  ) -> [Subscription: AccountReadinessFacts] {
    var facts: [Subscription: AccountReadinessFacts] = [:]
    for subscription in lookedFor {
      let isClaude = subscription.provider == .claude
      let homes = isClaude ? claudeConfigDirByWorkspace : codexHomeByWorkspace
      facts[subscription] = AccountReadinessFacts(
        isInstalled: !(isClaude ? claudeExecutablePath : codexExecutablePath).isEmpty,
        hasAccountFolder: homes[subscription.workspace] != nil,
        usage: usage(subscription), usageAt: usageAt(subscription), signInCheck: signInCheck(subscription),
        signInCheckAt: signInCheckAt(subscription))
    }
    return facts
  }
}
