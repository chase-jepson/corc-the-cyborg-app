import Foundation

/// What one source says about an account's sign-in. Two sources give one: usage (UsageCore's
/// `ReadinessSignalMapper`) and the sign-in check (PP5, UsageCore's `SignInMonitor`).
public enum SignInSignal: Sendable, Equatable, CaseIterable {
  /// Signed in to a plan: a usage reading arrived, or the sign-in check says signed in.
  case signedIn
  /// Only the sign-in check says this. Usage never does: its "not signed in" also covers an API-key
  /// login (A6).
  case signedOut
  /// Not signed in to a plan: usage's "not signed in" (signed out, or an API key only — usage cannot
  /// tell which), or the sign-in check found an API-key-only login.
  case noSubscriptionSignIn
  /// Nothing known: usage off, no reading yet, a probe error, a plan usage cannot read, no check.
  case unknown
}

/// The plain facts one account's readiness comes from (plan §5.2). The app gathers them; nothing here
/// reads the disk or runs a CLI.
public struct AccountReadinessFacts: Sendable, Equatable {
  /// The provider's binary was found at app launch.
  public let isInstalled: Bool
  /// The account's config folder exists.
  public let hasAccountFolder: Bool
  /// What usage says (`ReadinessSignalMapper`).
  public let usage: SignInSignal
  /// When usage's answer is from (a reading: when its numbers are from, which may be before it
  /// arrived); nil when not known.
  public let usageAt: Date?
  /// What the newest sign-in check says (PP5); `unknown` before one has answered.
  public let signInCheck: SignInSignal
  /// When the check answered; nil when not known.
  public let signInCheckAt: Date?

  public init(
    isInstalled: Bool, hasAccountFolder: Bool, usage: SignInSignal, usageAt: Date? = nil,
    signInCheck: SignInSignal = .unknown, signInCheckAt: Date? = nil
  ) {
    self.isInstalled = isInstalled
    self.hasAccountFolder = hasAccountFolder
    self.usage = usage
    self.usageAt = usageAt
    self.signInCheck = signInCheck
    self.signInCheckAt = signInCheckAt
  }

  /// The sign-in signals readiness weighs. When both sources know something, disagree, and say when,
  /// only the newer one counts: a sign-in from a terminal after a "signed out" check, or a "signed in"
  /// check after an old "not signed in" usage reading (review-pp5 LOW-1). Otherwise both count, and
  /// the order of `AccountReadiness`'s cases decides. It only ever drops a signal, never adds one, so
  /// it can never make an account "signed out" that both signals together would not.
  var weighedSignals: [SignInSignal] {
    let both = [signInCheck, usage]
    guard signInCheck != .unknown, usage != .unknown, signInCheck != usage,
      let signInCheckAt, let usageAt, signInCheckAt != usageAt
    else { return both }
    return [signInCheckAt > usageAt ? signInCheck : usage]
  }
}

/// Whether one account can start an agent now (plan §5.2): the first row that applies, in the order
/// of the cases. Only the four known-not-ready rows — the ones with a `reason` — may move a launch
/// form's starting pick; `ready` and `unknown` never do (A8).
public enum AccountReadiness: Sendable, Equatable, Hashable, CaseIterable {
  /// No binary at app launch.
  case notInstalled
  /// No config folder.
  case noAccount
  /// The sign-in check says no one is signed in.
  case signedOut
  /// Not signed in to a plan: usage says so (signed out, or an API-key-only login), or the sign-in
  /// check found an API-key-only login.
  case noSubscriptionSignIn
  /// A usage reading arrived, or the sign-in check says signed in.
  case ready
  /// Anything else: usage off, no reading yet, a probe error, a plan usage cannot read, no check.
  case unknown

  public init(_ facts: AccountReadinessFacts) {
    let signals = facts.weighedSignals
    if !facts.isInstalled {
      self = .notInstalled
    } else if !facts.hasAccountFolder {
      self = .noAccount
    } else if signals.contains(.signedOut) {
      self = .signedOut
    } else if signals.contains(.noSubscriptionSignIn) {
      self = .noSubscriptionSignIn
    } else if signals.contains(.signedIn) {
      self = .ready
    } else {
      self = .unknown
    }
  }

  /// Why `provider` is known not ready, as §5.2 shows it ("Claude is signed out"), with no closing
  /// period. nil when it is ready or unknown: then there is nothing to say, and nothing may move.
  public func reason(for provider: Provider) -> String? {
    reason(named: provider.rawValue.capitalized)
  }

  /// The same, about `name`: a provider ("Claude") or one of its accounts ("Claude Work", R23).
  public func reason(named name: String) -> String? {
    switch self {
    case .notInstalled: return "\(name) isn't installed"
    case .noAccount: return "No \(name) account"
    case .signedOut: return "\(name) is signed out"
    case .noSubscriptionSignIn: return "\(name) isn't signed in to a plan"
    case .ready, .unknown: return nil
    }
  }
}
