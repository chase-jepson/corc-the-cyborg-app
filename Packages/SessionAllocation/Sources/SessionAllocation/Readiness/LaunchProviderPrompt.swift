import Foundation

/// What an OPEN launch form says about its provider (R11–R13; plan §5.3, A8, R2): New Session's draft
/// and the Agents… sheet each keep one. It is decided at each opening with `LaunchProviderChoice`, and
/// again — with the newest facts — when the form's provider changes (review-ask LOW-4). Newer readiness
/// only ever brings gains into the ask that shows: it goes once the form's provider is no longer known
/// not ready (R2), and it adds "Use <other>" once the other provider can take the session. It never adds
/// an ask mid-view (A8), and it never takes a shown "Use <other>" button away (R13): a click then says
/// why it cannot switch.
public struct LaunchProviderPrompt: Sendable, Equatable {
  /// What the form shows now; `.quiet` while it is closed.
  public private(set) var start: LaunchProviderStart = .quiet
  /// Why the last "Use <other>" click did not switch (R13), shown under the ask; nil otherwise. It goes
  /// when the ask changes.
  public private(set) var switchFailure: String?
  /// The facts the shown ask was decided with, plus every gain since. nil while the form is closed.
  private var seen: LaunchReadiness?
  /// The newest facts the open form was given: a provider change decides with these. nil while closed.
  private var latest: LaunchReadiness?
  /// The account the ask names (a Relaunch's, R23); nil names the provider, as a launch form does.
  private var account: Workspace?

  public init() {}

  public var isOpen: Bool { seen != nil }

  /// The form opened on `provider`. Returns whether it asks: the caller then refreshes usage, so a
  /// "not signed in" that may be stale is read again now, not after its failure backoff (R2).
  /// `account`: the account the ask names — a Relaunch's (R23); a launch form names none.
  @discardableResult
  public mutating func opened(provider: Provider, readiness: LaunchReadiness, account: Workspace? = nil) -> Bool {
    seen = readiness
    latest = readiness
    self.account = account
    show(LaunchProviderChoice.start(provider: provider, readiness: readiness, account: account))
    if case .ask = start { return true }
    return false
  }

  /// The form's provider changed while it shows — Chase picked it, "Use <other>" took it, or a new
  /// Settings default moved it: decide again for it with the NEWEST facts (review-ask LOW-4), which the
  /// new ask then keeps its gains against. Nothing while closed.
  public mutating func picked(provider: Provider) {
    guard let latest else { return }
    seen = latest
    account = nil
    show(LaunchProviderChoice.start(provider: provider, readiness: latest))
  }

  /// Newer facts while the form shows. The shown ask keeps only their gains (`keepingGains`): it goes
  /// once `provider` — the form's own — is no longer known not ready (R2), and it offers the other
  /// provider once that one can take the session. A quiet form stays quiet: nothing asks mid-view (A8).
  /// A "Use <other>" failure goes once the facts would let the click through (review-ask LOW-2), so a
  /// stale "Codex is signed out…" never stays after Codex signs back in.
  public mutating func readinessChanged(_ readiness: LaunchReadiness, provider: Provider) {
    guard let seen else { return }
    latest = readiness
    let kept = seen.keepingGains(of: readiness)
    self.seen = kept
    guard case .ask = start else { return }
    show(LaunchProviderChoice.start(provider: provider, readiness: kept, account: account))
    if case .ask(let ask) = start, ask.switchBlockedReason(now: readiness) == nil {
      switchFailure = nil
    }
  }

  /// Chase clicked "Use <other>" (R13). Checks the facts of `now`, not what the form has seen: returns
  /// the provider to start this session on, or nil — with `switchFailure` saying why in plain words when
  /// the other provider is now known not ready or at its limit. Never a silent no-op while the button
  /// shows. The caller moves the form to the provider and then calls `picked(provider:)`.
  public mutating func useOther(now: LaunchReadiness) -> Provider? {
    guard case .ask(let ask) = start, let other = ask.switchTo else { return nil }
    latest = now
    if let blocked = ask.switchBlockedReason(now: now) {
      switchFailure = blocked
      return nil
    }
    switchFailure = nil
    return other
  }

  /// The form closed: the next opening decides again.
  public mutating func closed() {
    seen = nil
    latest = nil
    account = nil
    show(.quiet)
  }

  private mutating func show(_ start: LaunchProviderStart) {
    if start != self.start { switchFailure = nil }
    self.start = start
  }
}
