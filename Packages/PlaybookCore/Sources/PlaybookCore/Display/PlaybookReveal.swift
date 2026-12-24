import Foundation

/// A run the Playbooks window waits to show: the list did not show it when the request came, so the
/// window waits for a scan newer than `lastScanned`.
public struct PlaybookRevealWait<Run: Equatable>: Equatable {
  public let run: Run
  public let lastScanned: Date?

  public init(run: Run, lastScanned: Date?) {
    self.run = run
    self.lastScanned = lastScanned
  }
}

/// What the window does with a notification click's run.
public enum PlaybookRevealStep<Run: Equatable>: Equatable {
  /// Nothing asked or waited on.
  case idle
  /// Select it, then clear the request and the wait.
  case show(Run)
  /// Take it: wait for a scan newer than `since`, and ask for one.
  case wait(Run, since: Date?)
  case keepWaiting
  /// A newer scan still does not list it: clear the request and the wait.
  case drop
}

/// A notification click opens the Playbooks window at its run (plan §3.11). The route drops a request
/// no window took after a short time; a request the window took (it waits on it) outlives that, so a
/// slow first scan after a cold launch still ends on the clicked run.
public enum PlaybookReveal {
  /// `requested` is the route's request (nil once shown or dropped), `waiting` the one the window
  /// took, `lastScanned` when the last library scan ended.
  public static func step<Run: Equatable>(
    requested: Run?, waiting: PlaybookRevealWait<Run>?, isListed: (Run) -> Bool, lastScanned: Date?
  ) -> PlaybookRevealStep<Run> {
    guard let run = requested ?? waiting?.run else { return .idle }
    if isListed(run) { return .show(run) }
    guard let waiting, waiting.run == run else { return .wait(run, since: lastScanned) }
    guard let lastScanned, lastScanned > (waiting.lastScanned ?? .distantPast) else { return .keepWaiting }
    return .drop
  }

  /// The user picked a row while a reveal was asked for or waited on: their pick wins, so the late
  /// reveal is dropped instead of moving the selection away. (While a reveal is pending, only the user
  /// changes the selection: the window selects a first row only when nothing is pending.)
  public static func afterUserSelection<Run: Equatable>(
    requested: Run?, waiting: PlaybookRevealWait<Run>?
  ) -> PlaybookRevealStep<Run> {
    requested == nil && waiting == nil ? .idle : .drop
  }
}
