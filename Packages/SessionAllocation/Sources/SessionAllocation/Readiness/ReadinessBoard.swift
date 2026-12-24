import Foundation

/// Every account's readiness and each provider's (plan §5.2), from the facts the app gathers: Settings ▸
/// Agents shows the accounts, the launch forms ask about the providers. `forced` is the Debug-only
/// override (`ReadinessOverride`): a forced provider reads that state on every account and as a
/// provider, so the headed and live checks never sign out or edit Chase's real account folders.
public struct ReadinessBoard: Sendable, Equatable {
  /// One entry per account the app looks for — found or not (R3: a missing folder is `noAccount`).
  public let accounts: [Subscription: AccountReadiness]
  public let providers: ProviderReadiness

  public init(facts: [Subscription: AccountReadinessFacts], forced: [Provider: AccountReadiness] = [:]) {
    let accounts = Dictionary(
      uniqueKeysWithValues: facts.map { subscription, facts in
        (subscription, forced[subscription.provider] ?? AccountReadiness(facts))
      })
    self.accounts = accounts
    providers = forced.reduce(ProviderReadiness(accounts: accounts)) { readiness, override in
      readiness.replacing(override.key, with: override.value)
    }
  }
}

/// The Debug-only launch argument that forces providers' readiness for the headed and live checks
/// (plan PP4 #7, §8 L1): `--commandos-readiness claude=signedOut` or
/// `--commandos-readiness claude=noSubscriptionSignIn,codex=ready`. State names are `AccountReadiness`
/// case names. The app passes `isAllowed: false` in a Release build, so a Release build ignores it.
public enum ReadinessOverride {
  public static let argument = "--commandos-readiness"

  /// The forced states, or none when not allowed, absent, or malformed in any part.
  public static func parse(_ arguments: [String], isAllowed: Bool) -> [Provider: AccountReadiness] {
    guard isAllowed, let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
      return [:]
    }
    var forced: [Provider: AccountReadiness] = [:]
    for pair in arguments[index + 1].split(separator: ",", omittingEmptySubsequences: false) {
      let parts = pair.split(separator: "=", omittingEmptySubsequences: false)
      guard parts.count == 2, let provider = Provider(rawValue: String(parts[0])),
        let state = AccountReadiness.allCases.first(where: { "\($0)" == parts[1] })
      else { return [:] }
      forced[provider] = state
    }
    return forced
  }

  /// `--commandos-readiness-after 90`: the forced states apply only from 90 seconds after Corc first
  /// reads readiness (at launch). Until then readiness is real, so a headed check can start an agent
  /// while its provider is ready, let it exit, and then see its Relaunch ask (R23).
  public static let delayArgument = "--commandos-readiness-after"

  /// The delay in whole seconds; nil when not allowed, absent, or not a positive whole number.
  public static func delay(_ arguments: [String], isAllowed: Bool) -> Int? {
    guard isAllowed, let index = arguments.firstIndex(of: delayArgument), arguments.indices.contains(index + 1),
      let seconds = Int(arguments[index + 1]), seconds > 0
    else { return nil }
    return seconds
  }

  /// When the forced states start to apply, given the first readiness read: `delay` seconds after it,
  /// or the distant past with no delay — so the first read is forced too, whichever clock read comes
  /// first (corc LOW-2).
  public static func start(delay seconds: Int?, firstRead: Date) -> Date {
    seconds.map { firstRead.addingTimeInterval(TimeInterval($0)) } ?? .distantPast
  }
}
