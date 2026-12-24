import Foundation

/// What a launch form's ask reads (Chase's rulings R11 and R12, 2026-10-02): each provider's readiness,
/// and the providers known to be at their usage limit. The app builds it from readiness
/// (`ReadinessBoard`) and usage (`LaunchAdvisor.providersAtLimit`).
public struct LaunchReadiness: Sendable, Equatable {
  public private(set) var providers: ProviderReadiness
  /// Providers whose every account on this Mac is at 100 % of a plan window, from exact usage. Empty
  /// while usage is off: then no limit is known, and nothing is hidden (R12).
  public private(set) var atLimit: Set<Provider>

  public init(providers: ProviderReadiness, atLimit: Set<Provider> = []) {
    self.providers = providers
    self.atLimit = atLimit
  }

  /// The ask may offer to start this session on `provider` (R11, R12): it is ready, and it is not known
  /// to be at its usage limit. An unknown provider is not ready, so it is never offered.
  public func canStartSession(on provider: Provider) -> Bool {
    providers[provider] == .ready && !atLimit.contains(provider)
  }

  /// These facts with every gain `newer` shows: a provider that reads better takes its new state, and a
  /// provider no longer at its limit leaves the set. A loss is never taken, so an open form only ever
  /// withdraws its ask or adds the other provider to it — it never takes a button away (R13).
  func keepingGains(of newer: LaunchReadiness) -> LaunchReadiness {
    var kept = self
    for provider in Provider.allCases
    where ProviderReadiness.rank(newer.providers[provider]) < ProviderReadiness.rank(providers[provider]) {
      kept.providers = kept.providers.replacing(provider, with: newer.providers[provider])
    }
    kept.atLimit.formIntersection(newer.atLimit)
    return kept
  }
}
