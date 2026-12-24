import Foundation

/// One snapshot per main-actor turn, however many sources change in it (README contract 5; step 6 U2). The first
/// change of a turn asks the App to schedule ONE refresh for a later turn; the rest of that turn's changes ride on it.
/// So a notice posted and its banner published in one turn are swept once, after both — never between them, when the
/// slot would show no ask yet.
public struct CorcRefreshGate: Sendable, Equatable {
  /// A refresh is scheduled and has not run yet.
  public private(set) var isQueued = false

  public init() {}

  /// A source changed. True when the caller must schedule the refresh now: none is queued yet.
  public mutating func changed() -> Bool {
    guard !isQueued else { return false }
    isQueued = true
    return true
  }

  /// The queued refresh runs: the next change queues another.
  public mutating func running() {
    isQueued = false
  }
}
