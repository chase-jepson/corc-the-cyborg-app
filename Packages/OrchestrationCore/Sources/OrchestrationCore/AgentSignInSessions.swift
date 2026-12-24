import Foundation
import SessionAllocation

/// One sign-in session at a time per account (review L4): a second Sign In… while one still runs shows
/// that one instead of starting another — two `codex login` servers would fight over one port. The app
/// says whether a session still runs; this keeps no process state of its own.
///
/// It also says when a session's end needs a new watch (PP4 N2): the app watches each pane for a
/// limited time so its end refreshes readiness. A pane reused after its watch ran out gets a new one,
/// and one pane never has two.
///
/// And it holds back a new sign-in while the account's old one is being closed for it (R15, "Start a
/// New Sign-In Here"): the closed pane no longer counts as running, but its processes may still be
/// ending, and two logins must never race on the credential files.
public struct AgentSignInSessions: Sendable {
  private var sessions: [Subscription: UUID] = [:]
  /// The sessions whose end is being watched right now.
  private var watched: Set<UUID> = []
  /// The accounts whose old sign-in session is being closed right now.
  private var closing: Set<Subscription> = []

  public init() {}

  /// The account's sign-in session while it still runs; one that ended or closed is forgotten.
  public mutating func running(for subscription: Subscription, isRunning: (UUID) -> Bool) -> UUID? {
    guard let id = sessions[subscription] else { return nil }
    guard isRunning(id) else {
      sessions[subscription] = nil
      return nil
    }
    return id
  }

  public mutating func started(_ id: UUID, for subscription: Subscription) {
    sessions[subscription] = id
  }

  /// True when no watch is on `id` now — the caller starts one, which is now on record. False while
  /// one is: a second would refresh twice.
  public mutating func beginWatch(_ id: UUID) -> Bool {
    watched.insert(id).inserted
  }

  /// `id`'s watch stopped (the pane ended, or the watch ran out): a later reuse may watch it again.
  public mutating func endWatch(_ id: UUID) {
    watched.remove(id)
  }

  /// True when no close is under way for `subscription` — the caller closes its old session now, and no
  /// sign-in for it may start until `endClosing`. False while one is.
  public mutating func beginClosing(_ subscription: Subscription) -> Bool {
    closing.insert(subscription).inserted
  }

  public mutating func endClosing(_ subscription: Subscription) {
    closing.remove(subscription)
  }

  /// A sign-in for `subscription` must wait: its old session is still being closed.
  public func isClosing(_ subscription: Subscription) -> Bool {
    closing.contains(subscription)
  }
}

/// Why a sign-in could not start now.
public enum AgentSignInError: Error, Equatable, LocalizedError {
  /// The account's old sign-in is still being closed for a new one (R15).
  case stillClosing(Provider)

  public var errorDescription: String? {
    switch self {
    case .stillClosing(let provider): "The last \(provider.displayName) sign-in is still closing. Try again in a moment."
    }
  }
}
