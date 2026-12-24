import Foundation

/// Which of several overlapping loads may still show its result: only the newest. Review 2026-09-30:
/// a slow diff for file A failed after Chase selected file B; it posted A's error and blanked B's
/// diff. Each `begin()` hands out a ticket, and a result — value OR error — lands only while its
/// ticket is the newest. A ticket, not the selection, decides: after A, B, then A again, the first
/// load of A is dropped too.
public struct LatestLoad: Sendable, Equatable {
  public struct Ticket: Sendable, Equatable {
    fileprivate let number: UInt64
  }

  private var newest: UInt64 = 0

  public init() {}

  /// Starts a load. Every earlier ticket stops counting.
  public mutating func begin() -> Ticket {
    newest += 1
    return Ticket(number: newest)
  }

  public func isLatest(_ ticket: Ticket) -> Bool {
    ticket.number == newest
  }
}
