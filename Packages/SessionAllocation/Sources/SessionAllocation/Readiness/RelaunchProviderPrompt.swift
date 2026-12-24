import Foundation

/// What a Relaunch click does when the exited agent's account is known not ready (Chase's R23,
/// 2026-10-02): it shows the same ask New Session does (`LaunchProviderPrompt`, R11–R14), and the
/// relaunch does not run. With the account ready or unknown, the click relaunches exactly as before.
///
/// A resume belongs to one CLI and one account, so the session's own account decides
/// (`LaunchReadiness.relaunching`): another signed-in account of the same provider cannot resume it. The
/// ask names that account where "Claude" alone would be ambiguous or false (corc MED-1). "Use <other>"
/// cannot move the conversation either: it starts a NEW conversation on the other provider
/// (`RelaunchSwitch`), and the exited session stays, to be relaunched later. Nothing runs or switches
/// without a click (PP4, R11), and the popover never closes on its own (corc MED-2): once newer facts no
/// longer say the account is not ready, it says "… is ready now." (the account reads ready) or "Corc
/// can't tell if … is ready now." (it reads unknown), with Relaunch; facts that say not ready again bring
/// the ask back (review-relaunch2 MED-1). One popover at a time, about one session.
public struct RelaunchProviderPrompt: Sendable, Equatable {
  /// What a Relaunch click does.
  public enum Click: Sendable, Equatable {
    /// The account is ready or unknown: relaunch now, as before.
    case relaunch
    /// The ask shows, and the relaunch does not run. `opened`: this click opened it, or turned the
    /// popover back into it, so the caller reads usage again (R2), as a launch form does when it asks.
    case ask(opened: Bool)
  }

  /// The session the popover is about; nil while none shows.
  public private(set) var session: UUID?
  /// That session's account: the one its relaunch resumes on.
  public private(set) var subscription: Subscription?
  private var prompt = LaunchProviderPrompt()
  /// How many accounts of the session's provider this Mac has: with more than one, the popover names
  /// the account.
  private var providerAccounts = 0
  /// The popover names the account ("Claude Work"), not only the provider. Once it does, it keeps doing
  /// so until it closes.
  private var namesAccount = false
  /// What the popover says once the ask has gone; nil while the ask shows.
  private var settled: Settled?
  /// The ask's "Make <other> my default" box (R14), kept for the life of this session's popover: it keeps
  /// its check while the popover turns into "ready now" or "can't tell" and back into the ask, which
  /// builds the box anew (review-relaunch2 r3 NIT). Unchecked when the popover closes, so each popover
  /// opens unchecked: one session only, unless Chase checks it.
  public var makesDefault = false

  /// The account's newest state once it is no longer known not ready.
  private enum Settled: Sendable, Equatable {
    /// It reads ready: "… is ready now."
    case ready
    /// It reads unknown: "Corc can't tell if … is ready now." (review-relaunch2 MED-1).
    case cannotTell
  }

  public init() {}

  /// What the popover shows; nil while it is closed.
  public var shown: RelaunchAskShown? {
    guard session != nil, let subscription else { return nil }
    if case .ask(let ask) = prompt.start { return .ask(ask) }
    let name = LaunchProviderAsk.name(of: subscription.provider, account: namesAccount ? subscription.workspace : nil)
    switch settled {
    case .ready: return .readyNow("\(name) is ready now.")
    case .cannotTell: return .cannotTell("Corc can't tell if \(name) is ready now.")
    case nil: return nil
    }
  }

  /// Why the last "Use <other>" click did not start a session (R13), shown under the ask; nil otherwise.
  public var switchFailure: String? { prompt.switchFailure }

  /// The popover shows for session `id`.
  public func isShowing(about id: UUID) -> Bool {
    session == id
  }

  /// A Relaunch click on session `id`, which runs on `subscription`; `providerAccounts` is how many
  /// accounts of its provider this Mac has, and `readiness` what its relaunch reads now
  /// (`LaunchReadiness.relaunching`). While this session's ask shows, the click keeps it: the relaunch
  /// never runs while the ask is up. Once the popover says "ready now" or "can't tell", the click is its
  /// Relaunch (`relaunchNow`). Otherwise it decides with the facts of this moment: the ask, which
  /// replaces another session's popover, or the relaunch. The ask names the account when the provider
  /// has more than one here, or when the account is the missing one ("No Claude account" would be false
  /// while Claude Personal is set up).
  public mutating func clicked(
    _ id: UUID, subscription: Subscription, providerAccounts: Int, readiness: LaunchReadiness
  ) -> Click {
    if session == id {
      if prompt.start.isAsk { return .ask(opened: false) }
      return relaunchOrAsk(now: readiness)
    }
    closed()
    self.subscription = subscription
    self.providerAccounts = providerAccounts
    guard ask(readiness) else {
      closed()
      return .relaunch
    }
    session = id
    return .ask(opened: true)
  }

  /// Newer facts for the asked session's account (`LaunchReadiness.relaunching`). The ask keeps only
  /// their gains (R2, R13): it adds "Use <other>" once that provider can take a session. Once the account
  /// is no longer known not ready, the popover says what it reads now — "ready now" or "can't tell" — and
  /// keeps following the facts: known not ready again brings the ask back, with the facts of now
  /// (review-relaunch2 MED-1). The popover stays, and only the user's Relaunch relaunches (`relaunchNow`).
  public mutating func readinessChanged(_ readiness: LaunchReadiness) {
    guard session != nil, let subscription else { return }
    if prompt.start.isAsk {
      prompt.readinessChanged(readiness, provider: subscription.provider)
      if prompt.start.isAsk { return }
    }
    follow(readiness)
  }

  /// The popover's Relaunch, while it says "ready now" or "can't tell": checks the facts of `now` first,
  /// as "Use <other>" does (R13). With the account known not ready now, the ask shows again with those
  /// facts, and nothing relaunches (`.ask(opened: true)`). Otherwise the popover closes, and the caller
  /// relaunches the session it was about (`.relaunch`). nil while the ask shows — it has no Relaunch — or
  /// while no popover does.
  public mutating func relaunchNow(now: LaunchReadiness) -> Click? {
    guard session != nil, !prompt.start.isAsk else { return nil }
    return relaunchOrAsk(now: now)
  }

  /// "Use <other>" (R11, R13): checks the facts of `now` first. When the other provider can take a
  /// session, the ask closes, and the switch says what to start. Otherwise nothing changes, and
  /// `switchFailure` says why.
  public mutating func useOther(now: LaunchReadiness) -> RelaunchSwitch? {
    guard let session, let subscription, let other = prompt.useOther(now: now) else { return nil }
    closed()
    return RelaunchSwitch(session: session, from: subscription, to: other)
  }

  /// "Sign In to <provider>…": the account to sign in — the session's own, which its relaunch resumes on
  /// — or nil when the ask does not offer it. The ask closes, so the next click decides again.
  public mutating func signIn() -> Subscription? {
    guard case .ask(let ask) = prompt.start, ask.fix == .signIn, let subscription else { return nil }
    closed()
    return subscription
  }

  /// The popover closed: dismissed, its session gone, or an action taken. The next click decides again.
  public mutating func closed() {
    session = nil
    subscription = nil
    providerAccounts = 0
    namesAccount = false
    settled = nil
    makesDefault = false
    prompt.closed()
  }

  /// The popover's Relaunch, or a ⟲ click on its session, while it does not ask: with the account known
  /// not ready `now`, the ask shows again; otherwise the popover closes, and the session relaunches.
  private mutating func relaunchOrAsk(now: LaunchReadiness) -> Click {
    guard let subscription, LaunchProviderFix(now.providers[subscription.provider]) != nil else {
      closed()
      return .relaunch
    }
    ask(now)
    return .ask(opened: true)
  }

  /// The popover does not ask: it says what the account reads now, or asks again once it is known not
  /// ready.
  private mutating func follow(_ readiness: LaunchReadiness) {
    guard let subscription else { return }
    switch readiness.providers[subscription.provider] {
    case .ready: settled = .ready
    case .unknown: settled = .cannotTell
    case .notInstalled, .noAccount, .signedOut, .noSubscriptionSignIn: ask(readiness)
    }
  }

  /// Shows the ask about the session's account with `readiness`, decided afresh. Returns whether it asks:
  /// false while the account is ready or unknown.
  @discardableResult
  private mutating func ask(_ readiness: LaunchReadiness) -> Bool {
    guard let subscription else { return false }
    if providerAccounts > 1 || readiness.providers[subscription.provider] == .noAccount { namesAccount = true }
    settled = nil
    return prompt.opened(
      provider: subscription.provider, readiness: readiness, account: namesAccount ? subscription.workspace : nil)
  }
}

/// What a Relaunch's popover shows (R23).
public enum RelaunchAskShown: Sendable, Equatable {
  /// The account is known not ready: New Session's ask.
  case ask(LaunchProviderAsk)
  /// Newer facts read the account ready: "Claude Work is ready now.", with Relaunch as the default
  /// button (corc MED-2). The popover never closes under the user.
  case readyNow(String)
  /// Newer facts read the account unknown: "Corc can't tell if Claude Work is ready now.", with
  /// Relaunch as the default button, as a Relaunch click resumes at once when Corc cannot tell
  /// (review-relaunch2 MED-1).
  case cannotTell(String)
}

/// What a Relaunch ask's "Use <other>" starts (R23): a NEW session on `to`, since a conversation belongs
/// to one CLI. The exited `session` stays as it is, with its Relaunch.
public struct RelaunchSwitch: Sendable, Equatable {
  /// The exited session the ask was about.
  public let session: UUID
  /// Its account: the new session takes the account on the same side (personal or work) when it can.
  public let from: Subscription
  /// The provider the new session runs on.
  public let to: Provider
}

extension LaunchReadiness {
  /// What a Relaunch of `subscription`'s session asks with (R23): that account's readiness stands for its
  /// provider — a resume cannot move to another account — and the other provider keeps its best
  /// account's, since "Use <other>" may start a new session on any of its accounts.
  public func relaunching(_ subscription: Subscription, accountReadiness: AccountReadiness) -> LaunchReadiness {
    LaunchReadiness(providers: providers.replacing(subscription.provider, with: accountReadiness), atLimit: atLimit)
  }
}

extension ReadinessBoard {
  /// The account a Relaunch ask's "Use <other>" starts its new session on (R23), among `available`
  /// (this Mac's accounts of `provider`): the one on `side` while it is ready, else the first ready one;
  /// nil when none is. A provider is ready when its best account is, so another account may not be.
  public func readyAccount(of provider: Provider, preferring side: Workspace, among available: [Workspace])
    -> Workspace?
  {
    let ordered = available.filter { $0 == side } + available.filter { $0 != side }
    return ordered.first { accounts[Subscription(provider: provider, workspace: $0)] == .ready }
  }
}

extension RelaunchAskShown {
  /// The account a Relaunch ask's note names (corc LOW-4): the one "Use <other>" starts its new session
  /// on — `newSessionAccount` of the other provider — when it is on the other side (personal ↔ work) from
  /// the exited session's `subscription`. nil when it is on the same side, when there is none, or when the
  /// popover offers no "Use <other>".
  public func otherSideAccount(from subscription: Subscription, newSessionAccount: (Provider) -> Workspace?)
    -> Workspace?
  {
    guard case .ask(let ask) = self, let other = ask.switchTo, let account = newSessionAccount(other) else {
      return nil
    }
    return account == subscription.workspace ? nil : account
  }
}

extension LaunchProviderAsk {
  /// The line under a Relaunch's ask while it offers "Use <other>" (R23): "Use Codex starts a new
  /// conversation in the same folder. This one stays on Claude." A session that ran in an Own copy gets a
  /// new one: its copy keeps its work for its own relaunch. `otherSideAccount`: the account the new
  /// session takes when it is on the other side (personal ↔ work) — then the line names it: "… with Codex
  /// Personal in the same folder" (corc LOW-4). nil without "Use <other>".
  public func relaunchSwitchNote(inOwnCopy: Bool, otherSideAccount: Workspace?) -> String? {
    guard let switchTitle, let other = switchTo else { return nil }
    let with = otherSideAccount.map { " with \(other.displayName) \($0.displayName)" } ?? ""
    return "\(switchTitle) starts a new conversation\(with) \(Self.place(inOwnCopy)). This one stays on \(name)."
  }

  /// The help tag of a Relaunch ask's "Use <other>": "Start a new Codex session in the same folder", or
  /// "Start a new Codex Personal session …" for an account on the other side.
  public func relaunchSwitchHelp(inOwnCopy: Bool, otherSideAccount: Workspace?) -> String? {
    guard let other = switchTo else { return nil }
    let session = ([other.displayName] + [otherSideAccount?.displayName].compactMap { $0 }).joined(separator: " ")
    return "Start a new \(session) session \(Self.place(inOwnCopy))"
  }

  private static func place(_ inOwnCopy: Bool) -> String {
    inOwnCopy ? "in a new Own copy" : "in the same folder"
  }
}
