import Foundation

/// Each provider's readiness: its best account's (plan §5.2), in the order
/// ready > unknown > noSubscriptionSignIn > signedOut > noAccount > notInstalled.
public struct ProviderReadiness: Sendable, Equatable {
  private var best: [Provider: AccountReadiness]

  /// One entry per account the app knows, including one whose folder is missing (`noAccount`). A
  /// provider with no entry is `unknown`: no facts, no claim — so it never moves a pick.
  public init(accounts: [Subscription: AccountReadiness]) {
    var best: [Provider: AccountReadiness] = [:]
    for (subscription, readiness) in accounts {
      let current = best[subscription.provider]
      if current.map({ Self.rank(readiness) < Self.rank($0) }) ?? true {
        best[subscription.provider] = readiness
      }
    }
    self.best = best
  }

  public subscript(provider: Provider) -> AccountReadiness {
    best[provider] ?? .unknown
  }

  /// The same readiness with `provider` read as `readiness`, whatever its accounts said.
  public func replacing(_ provider: Provider, with readiness: AccountReadiness) -> ProviderReadiness {
    var copy = self
    copy.best[provider] = readiness
    return copy
  }

  /// Lower is better.
  static func rank(_ readiness: AccountReadiness) -> Int {
    switch readiness {
    case .ready: 0
    case .unknown: 1
    case .noSubscriptionSignIn: 2
    case .signedOut: 3
    case .noAccount: 4
    case .notInstalled: 5
    }
  }
}
