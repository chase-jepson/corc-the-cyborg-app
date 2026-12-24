import Darwin
import Foundation

// ReattachableFrameHost — the Session Host's reattachment substrate for Foundation Task 4 sub-task 4c.
//
// The host reads the PTY master into ordered `TerminalFrame`s (via `PTYSession.readAll`, sinking each
// frame into `ingest`). It ALWAYS logs and keeps draining, EVEN when no consumer (a renderer/engine
// stand-in) is attached — that continuous draining is what stops the kernel PTY buffer from filling and
// blocking the child. A consumer may DETACH and later REATTACH presenting its last-seen sequence; the
// host replays the logged gap so the consumer sees a byte-for-byte-continuous stream with no live
// backpressure on the child.
//
// The `// MUTATION POINT (4c-…)` seams are the enumerated controls; each is caught by exactly one named
// test in ReattachmentTests.
public final class ReattachableFrameHost: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [TerminalFrame] = []
  private var consumer: ((TerminalFrame) -> Void)?
  private var lastLogged: UInt64?

  public init() {}

  /// The host's frame sink — pass to `PTYSession.readAll`. Logs every frame (so a reattaching consumer
  /// can replay the gap) and delivers live only while a consumer is attached. The host keeps reading
  /// regardless, which is what prevents the child from blocking on a full PTY buffer.
  public func ingest(_ frame: TerminalFrame) {
    lock.lock()
    // MUTATION POINT (4c-log-truncation): the log retains EVERY frame. Dropping frames here (e.g. keep
    // only even sequences) creates a replay gap — caught by the continuity-checksum test.
    log.append(frame)
    lastLogged = frame.sequence
    let live = consumer
    lock.unlock()
    live?(frame)
    // MUTATION POINT (4c-backpressure): the host must NOT stall while detached — it keeps draining so
    // the child never blocks. Inserting a block-until-reattached loop here fills the kernel PTY buffer
    // and freezes the child's write progress — caught by the child-write-progress test.
  }

  /// Detach the consumer. Returns the last sequence it had seen (its resume point). The host keeps
  /// reading and logging while detached.
  @discardableResult
  public func detach() -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    // MUTATION POINT (4c-detach-zero): a real detach clears the live consumer, so frames produced while
    // detached reach it ONLY via replay. Leaving the consumer attached (a no-op detach) makes the
    // detach window empty — caught by the non-empty-detach-window assertion.
    consumer = nil
    return lastLogged
  }

  /// Reattach: replay every logged frame AFTER `afterSequence` to `sink`, then set `sink` live. Returns
  /// the replayed sequence range (nil if nothing was replayed).
  @discardableResult
  public func reattach(afterSequence: UInt64?, sink: @escaping (TerminalFrame) -> Void) -> ClosedRange<UInt64>? {
    lock.lock()
    defer { lock.unlock() }
    // MUTATION POINT (4c-replay-sequence): the gap starts at afterSequence + 1. Replaying from the
    // wrong point either SKIPS a frame (from +2 → a gap, caught by the continuity checksum) or REPEATS
    // one (from +0 → a duplicate, caught by the exactly-once assertion — the collector dedups by key, so
    // the checksum alone would not see the repeat).
    let start = afterSequence.map { $0 + 1 } ?? 0
    var replayed: [UInt64] = []
    for frame in log where frame.sequence >= start {
      sink(frame)
      replayed.append(frame.sequence)
    }
    consumer = sink
    guard let lo = replayed.first, let hi = replayed.last else { return nil }
    return lo...hi
  }

  /// The last sequence logged so far (the host has read this far), for the test to pace detach windows.
  public var lastLoggedSequence: UInt64? {
    lock.lock()
    defer { lock.unlock() }
    return lastLogged
  }
}
