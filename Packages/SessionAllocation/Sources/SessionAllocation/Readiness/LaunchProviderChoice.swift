import Foundation

/// What a launch form shows about its provider. Readiness never switches the provider (Chase,
/// 2026-10-01: "if logged out it should ask for login or confirm switch"), so there is no provider here
/// to move: the form stays on its pick until Chase chooses.
public enum LaunchProviderStart: Sendable, Equatable {
  /// Ready or unknown: nothing to say.
  case quiet
  /// The one ask (R11): the fix the provider needs, and maybe "Use <other>".
  case ask(LaunchProviderAsk)

  /// The ask shows. Launch is then off (corc, review-ask MED b): launching a CLI that is not ready
  /// would start a second login outside the sign-in sessions (R15), never read readiness again, and
  /// could bill API credit through a key in the environment.
  public var isAsk: Bool {
    if case .ask = self { return true }
    return false
  }
}

/// The fix the ask's primary button offers, named for why the provider is not ready (R11). No readiness
/// state means "out of date", so there is no update fix.
public enum LaunchProviderFix: Sendable, Equatable, CaseIterable {
  /// Signed out, or not signed in to a plan: the provider's own sign-in, in a new session.
  case signIn
  /// No binary at app launch: the provider's install page.
  case install
  /// No account folder at app launch: the provider's setup page.
  case setUp

  /// The fix for `readiness`, or nil when it is ready or unknown: then nothing asks.
  public init?(_ readiness: AccountReadiness) {
    switch readiness {
    case .signedOut, .noSubscriptionSignIn: self = .signIn
    case .notInstalled: self = .install
    case .noAccount: self = .setUp
    case .ready, .unknown: return nil
    }
  }
}

/// The ask a launch form shows when its provider is known not ready (R11): why, the fix as the primary
/// action, and "Use <other>" as the secondary when the other provider is ready and not at its usage
/// limit (R12). A hand pick and the default pick get the same ask.
public struct LaunchProviderAsk: Sendable, Equatable {
  /// The form's provider — the one that is not ready. The form stays on it until Chase chooses.
  public let provider: Provider
  /// Why it is not ready: never `ready` or `unknown`.
  public let readiness: AccountReadiness
  public let fix: LaunchProviderFix
  /// The secondary action's provider: the other one, while it can take this session.
  public let switchTo: Provider?
  /// The account the ask is about by name — a Relaunch's, where "Claude" alone would be ambiguous or
  /// false (R23): its provider has more than one account on this Mac, or the account is the missing
  /// one. nil names the provider only, as a launch form does.
  public let account: Workspace?

  /// nil when `readiness` is ready or unknown: nothing to ask.
  public init?(provider: Provider, readiness: AccountReadiness, switchTo: Provider?, account: Workspace? = nil) {
    guard let fix = LaunchProviderFix(readiness) else { return nil }
    self.provider = provider
    self.readiness = readiness
    self.fix = fix
    self.switchTo = switchTo
    self.account = account
  }

  /// "Claude", or "Claude Work" when the ask names its account.
  public var name: String {
    Self.name(of: provider, account: account)
  }

  /// "Claude", or "Claude Work" with an account: what an ask, or a Relaunch's popover once the ask has
  /// gone, calls the provider or account it is about.
  static func name(of provider: Provider, account: Workspace?) -> String {
    account.map { "\(provider.displayName) \($0.displayName)" } ?? provider.displayName
  }

  /// The line above the buttons. A state found only at app launch says what else it takes. A missing
  /// CLI is the provider's, whichever account the ask names.
  public var message: String {
    switch fix {
    case .signIn: return "\(readiness.reason(named: name) ?? "\(name) isn't ready")."
    case .install: return "\(provider.displayName) isn't installed. Restart Corc after you install it."
    case .setUp: return "No \(name) account on this Mac. Restart Corc after you set one up."
    }
  }

  /// The primary button: "Sign In to Claude…", "Install Claude…", "Set Up Claude…" ("Sign In to Claude
  /// Work…" when the ask names its account). Each opens more steps (a sign-in session or a web page), so
  /// each ends in an ellipsis.
  public var fixTitle: String {
    switch fix {
    case .signIn: return "Sign In to \(name)…"
    case .install: return "Install \(provider.displayName)…"
    case .setUp: return "Set Up \(name)…"
    }
  }

  /// The primary button's help tag. The pages are the provider's, whichever account the ask names.
  public var fixHelp: String {
    let provider = provider.displayName
    switch fix {
    case .signIn where account != nil: return "Run \(provider)'s own sign-in for \(name) in a new session"
    case .signIn: return "Run \(provider)'s own sign-in in a new session"
    case .install: return "Open \(provider)'s install page in your browser"
    case .setUp: return "Open \(provider)'s setup page in your browser"
    }
  }

  /// The secondary button: "Use Codex".
  public var switchTitle: String? {
    switchTo.map { "Use \($0.displayName)" }
  }

  /// The checkbox next to the secondary button (R14): "Make Codex my default" — nil when there is no
  /// secondary button, or when that provider already is `currentDefault` (a hand pick of the other one).
  public func makeDefaultTitle(currentDefault: Provider) -> String? {
    guard let switchTo, switchTo != currentDefault else { return nil }
    return "Make \(switchTo.displayName) my default"
  }

  /// R13: why "Use <other>" cannot start this session with the facts of `now`, or nil when it can. Only
  /// what is KNOWN blocks it: the other provider now known not ready, or known at its usage limit. An
  /// unknown state (a probe error during a refresh) never blocks — the button was offered on a ready
  /// reading, and nothing since says otherwise.
  public func switchBlockedReason(now: LaunchReadiness) -> String? {
    guard let other = switchTo else { return nil }
    let stays = "This session stays on \(name)."
    if let reason = now.providers[other].reason(for: other) {
      return "\(reason). \(stays)"
    }
    if now.atLimit.contains(other) {
      return "\(other.displayName) is at its usage limit. \(stays)"
    }
    return nil
  }
}

/// What New Session and the Agents… sheet say about their provider (R11; plan §5.3, A8). Decided at
/// each opening, and again when Chase picks a provider. Readiness never moves the provider, a running
/// session, or a relaunch, and a provider that is only busy is not asked about.
public enum LaunchProviderChoice {
  /// `provider` is the form's provider — the Settings default or a hand pick alike (R11). `unknown`
  /// and `ready` never ask: no false prompts. `account`: the account the ask names (a Relaunch's, R23).
  public static func start(provider: Provider, readiness: LaunchReadiness, account: Workspace? = nil)
    -> LaunchProviderStart
  {
    let other = provider.other
    let ask = LaunchProviderAsk(
      provider: provider, readiness: readiness.providers[provider],
      switchTo: readiness.canStartSession(on: other) ? other : nil, account: account)
    return ask.map { .ask($0) } ?? .quiet
  }
}

extension Provider {
  /// The provider a launch form offers instead.
  public var other: Provider {
    switch self {
    case .claude: .codex
    case .codex: .claude
    }
  }

  /// "Claude", "Codex".
  public var displayName: String { rawValue.capitalized }
}
