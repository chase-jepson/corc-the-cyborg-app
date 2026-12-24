import Foundation
import SessionAllocation

/// Which account answers (plan §4.5, SHOULD-4; item 1): the first READY Claude account that is not at
/// its own limit, else the first ready Codex account that is not; only then an account whose readiness
/// is unknown gets its one try, Claude first. Signed out, not signed in to a plan, no account and not
/// installed never get a call. One account per question: a call that fails does not move on.
public enum CorcAccountChoice: Sendable, Equatable {
  case claude(CorcAccount)
  case codex(CorcAccount)
  /// No account can answer: the local Help lookup does.
  case none(CorcLookupReason)

  /// `isCodexOpen`: whether the audit gate lets Corc's Codex command be built (`CorcCodexFence.isOpen`).
  /// While it is closed no Codex account is picked. With no pick, the lookup says why: Codex is off for
  /// answers (a Codex account could have answered), every ready or unknown account is at its limit, or
  /// no model is signed in.
  public static func choose(_ accounts: [CorcAccount], isCodexOpen: Bool) -> CorcAccountChoice {
    for readiness in callable {
      if let account = first(.claude, readiness, in: accounts) { return .claude(account) }
      if isCodexOpen, let account = first(.codex, readiness, in: accounts) { return .codex(account) }
    }
    if callable.contains(where: { first(.codex, $0, in: accounts) != nil }) { return .none(.codexOff) }
    if accounts.contains(where: { callable.contains($0.readiness) }) { return .none(.atLimit) }
    return .none(.noModel)
  }

  /// The readiness an account may be called with, in the order they are tried.
  private static let callable: [AccountReadiness] = [.ready, .unknown]

  private static func first(_ provider: Provider, _ readiness: AccountReadiness, in accounts: [CorcAccount]) -> CorcAccount? {
    accounts.first { $0.provider == provider && $0.readiness == readiness && $0.limit != .atLimit }
  }
}
