import Foundation
import SessionAllocation

/// What the usage view, the launch advice and readiness read for one account: its honesty state, the
/// same state mapped into `QuotaFacts`, the typed failure behind an unavailable state, and whether a
/// probe is running for it right now.
public struct AccountUsage: Sendable, Equatable {
  public let subscription: Subscription
  public let state: UsageState
  /// For `LaunchAdvisor`. Only `.fresh` maps to `.exact` facts.
  public let quota: MappedQuota
  /// Why the newest probe failed, typed — `state` keeps only its text (A6). nil while usage is off,
  /// and once a later probe reads numbers. For `ReadinessSignalMapper`.
  public let failure: UsageFailure?
  /// A probe for this account is running (drives a busy Refresh button).
  public let isRefreshing: Bool
  /// When the newest probe — the one `state` and `failure` come from — finished. nil while usage is off
  /// and before the first probe. Readiness weighs it against the sign-in check's time (review-pp5 LOW-1).
  public let outcomeAt: Date?

  public init(
    subscription: Subscription, state: UsageState, quota: MappedQuota, failure: UsageFailure? = nil,
    isRefreshing: Bool, outcomeAt: Date? = nil
  ) {
    self.subscription = subscription
    self.state = state
    self.quota = quota
    self.failure = failure
    self.isRefreshing = isRefreshing
    self.outcomeAt = outcomeAt
  }
}

/// The "Show usage" opt-in, kept in `UserDefaults`. OFF until Chase turns it on (Q2).
public struct UsageOptIn {
  public static let defaultsKey = "commandos.usage.enabled"
  private let load: () -> Bool
  private let save: (Bool) -> Void

  /// A missing key reads as false, so a fresh install polls nothing.
  public init(defaults: UserDefaults = .standard) {
    self.init(load: { defaults.bool(forKey: Self.defaultsKey) }, save: { defaults.set($0, forKey: Self.defaultsKey) })
  }

  /// Kept somewhere other than `UserDefaults`: tests keep it in memory, with no defaults suite.
  init(load: @escaping () -> Bool, save: @escaping (Bool) -> Void) {
    self.load = load
    self.save = save
  }

  public var isEnabled: Bool {
    get { load() }
    nonmutating set { save(newValue) }
  }
}
