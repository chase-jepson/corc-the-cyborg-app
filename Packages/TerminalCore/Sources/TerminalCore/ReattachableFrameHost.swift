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
// The `// MUTATION POINT (4c-…)` seams are the enumerated controls. ReattachmentTests (Prototypes/
// FoundationProofs) caught each one by name. In TerminalCore, ReattachableFrameHostTests guard the
// log, detach and replay seams (named at each point); the backpressure seam has no TerminalCore guard yet.
//
// A consumer is called under the host's lock, live and in replay alike (review-i1b), so it must never
// call back into the host. That is what makes a detach exact: it never returns while a frame is on its
// way to the consumer it removes, and its resume point is the last frame that consumer was handed —
// never one logged while no consumer was attached. A hide-then-show of a live pane loses no frame, and
// so no answer to a query in one (ReattachableFrameHostTests). That promise holds for a synchronous
// consumer. A consumer that hops threads (the App's sink uses DispatchQueue.main.async) must finish or
// drain its hopped work before a re-show, or a frame can still be in flight when the next one attaches.
public final class ReattachableFrameHost: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [TerminalFrame] = []
  private var consumer: ((Int, TerminalFrame) -> Void)?
  private var lastLogged: UInt64?
  /// The last frame a consumer was handed, live or by replay: the resume point `detach` returns.
  private var lastDelivered: UInt64?

  public init() {}

  /// The host's frame sink — pass to `PTYSession.readAll`. Logs every frame (so a reattaching consumer
  /// can replay the gap) and delivers live only while a consumer is attached. The host keeps reading
  /// regardless, which is what prevents the child from blocking on a full PTY buffer.
  public func ingest(_ frame: TerminalFrame) {
    lock.lock()
    defer { lock.unlock() }
    // MUTATION POINT (4c-log-truncation): the log retains EVERY frame. Dropping frames here (e.g. keep
    // only even sequences) creates a replay gap — guarded by the exact-sequence checks in ReattachableFrameHostTests.
    log.append(frame)
    lastLogged = frame.sequence
    // Handed out under the lock, with the resume point (review-i1b): a call after the unlock could still
    // run after a detach that already returned this frame's sequence.
    if let live = consumer {
      live(log.count - 1, frame)
      lastDelivered = frame.sequence
    }
    // MUTATION POINT (4c-backpressure): the host must NOT stall while detached — it keeps draining so
    // the child never blocks. Inserting a block-until-reattached loop here fills the kernel PTY buffer
    // and freezes the child's write progress. No TerminalCore test guards this yet.
  }

  /// Detach the consumer. Returns the last sequence it was handed (its resume point; nil when none was
  /// ever handed out). Once it returns, the consumer is never called again. The host keeps reading and
  /// logging while detached, and a second detach returns the same point.
  @discardableResult
  public func detach() -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    // MUTATION POINT (4c-detach-zero): a real detach clears the live consumer, so frames produced while
    // detached reach it ONLY via replay. Leaving the consumer attached (a no-op detach) makes the
    // detach window empty — guarded by testASecondDetachKeepsTheResumePointOfTheFramesHandedOut.
    consumer = nil
    return lastDelivered
  }

  /// An asynchronous shell renderer can stop with some handed frames still waiting. Resume from
  /// the last frame this attachment actually owned for rendering, even across a second detach.
  public func detach(renderedThrough sequence: UInt64?) {
    lock.withLock {
      consumer = nil
      lastDelivered = sequence
    }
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
    // the checksum alone would not see the repeat). TerminalCore guards: the replay-range assertions in
    // testASecondDetachKeepsTheResumePointOfTheFramesHandedOut and testReplayedFramesCountAsHandedOut.
    let start = afterSequence.map { $0 + 1 } ?? 0
    var replayed: [UInt64] = []
    for frame in log where frame.sequence >= start {
      sink(frame)
      replayed.append(frame.sequence)
    }
    consumer = { _, frame in sink(frame) }
    lastDelivered = replayed.last ?? afterSequence
    guard let lo = replayed.first, let hi = replayed.last else { return nil }
    return lo...hi
  }

  /// Subscribe a renderer that reads from this immutable log by offset. Publish a pre-existing replay
  /// as one range, then one offset per live frame. Both callbacks run under the host lock and must
  /// only publish their handoff. They must never call back into the host or wait for rendering.
  public func tryAttachOffsets(
    afterSequence: UInt64?, replay: (Range<Int>) -> Void,
    live: @escaping (Int, TerminalFrame) -> Void
  ) -> Bool {
    guard lock.try() else { return false }
    defer { lock.unlock() }
    var first = 0
    if let afterSequence {
      var end = log.count
      while first < end {
        let middle = first + (end - first) / 2
        if log[middle].sequence <= afterSequence { first = middle + 1 } else { end = middle }
      }
    }
    if first < log.count { replay(first..<log.count) }
    consumer = live
    lastDelivered = first < log.count ? log.last?.sequence : afterSequence
    return true
  }

  /// Copy only a bounded prefix of the handed range. An occupied producer lock yields another turn.
  /// Each copy shares its frame's immutable Data, without retaining the backing array of the whole log.
  public func tryFrames(in offsets: Range<Int>, limit: Int) -> [TerminalFrame]? {
    precondition(limit > 0)
    guard lock.try() else { return nil }
    defer { lock.unlock() }
    precondition(offsets.lowerBound >= 0 && offsets.upperBound <= log.count)
    let count = min(limit, offsets.count)
    return Array(log[offsets.lowerBound..<(offsets.lowerBound + count)])
  }

  /// The last sequence logged so far (the host has read this far), for the test to pace detach windows.
  public var lastLoggedSequence: UInt64? {
    lock.lock()
    defer { lock.unlock() }
    return lastLogged
  }
}
