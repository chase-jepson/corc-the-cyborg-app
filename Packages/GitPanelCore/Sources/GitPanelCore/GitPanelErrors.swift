import Foundation

/// What the Git panel's error line shows, and when it goes away (QA 2026-09-30: a failed push's
/// message vanished on the next auto-refresh, before it could be read).
///
/// - A failed ACTION — something Chase ran: stage, commit, push, switch branch… — stays until he
///   dismisses it or that same action succeeds. Refreshes never clear it.
/// - A failed LOAD — reading the folder's state: status, branches, history, stashes, a diff — clears
///   when that same load next succeeds: the failing condition is gone.
///
/// An action's message shows before a load's; the newest of each kind wins.
public struct GitPanelErrors: Sendable, Equatable {
  public enum Action: Sendable, Equatable {
    case stage, unstage, commit, push, fetch, pull, discard, switchBranch, createBranch, stash
  }

  public enum Load: Sendable, Equatable {
    case status, branches, history, stashes, diff
  }

  private struct Failure<Source: Sendable & Equatable>: Sendable, Equatable {
    let source: Source
    let message: String
  }

  private var actionFailure: Failure<Action>?
  /// Oldest first, at most one per load.
  private var loadFailures: [Failure<Load>] = []

  public init() {}

  public var message: String? {
    actionFailure?.message ?? loadFailures.last?.message
  }

  /// `load` failed and has not worked since. A failed status means the panel can't tell whether the
  /// tree is clean.
  public func hasFailed(_ load: Load) -> Bool {
    loadFailures.contains { $0.source == load }
  }

  public mutating func actionFailed(_ action: Action, message: String) {
    actionFailure = Failure(source: action, message: message)
  }

  public mutating func actionSucceeded(_ action: Action) {
    if actionFailure?.source == action { actionFailure = nil }
  }

  public mutating func loadFailed(_ load: Load, message: String) {
    loadFailures.removeAll { $0.source == load }
    loadFailures.append(Failure(source: load, message: message))
  }

  public mutating func loadSucceeded(_ load: Load) {
    clear(load)
  }

  /// Drops `load`'s error without it having worked — e.g. a diff error once another file is selected.
  public mutating func clear(_ load: Load) {
    loadFailures.removeAll { $0.source == load }
  }

  public mutating func dismiss() {
    actionFailure = nil
    loadFailures = []
  }
}
