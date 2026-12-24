import Foundation
import TerminalCore

/// Caps a session's in-memory scrollback (WS-B ruling, command-orc 2026-09-08: bound the frame log,
/// oldest-eviction). The cap is a BYTE count, not a line count: a `TerminalFrame` is a raw PTY chunk
/// with no line boundaries guaranteed — measuring "lines" would mean decoding bytes the frame layer
/// deliberately never touches (`TerminalFrame` is byte-exact by contract). ~5 MB is the default,
/// matching the ruling's alternate figure; callers needing a different budget pass their own.
public struct ScrollbackCap: Sendable, Equatable {
  public let maxBytes: Int

  /// Default per-session scrollback budget: ~5 MB.
  public static let defaultMaxBytes = 5 * 1_024 * 1_024

  public init(maxBytes: Int = ScrollbackCap.defaultMaxBytes) {
    self.maxBytes = maxBytes
  }
}

/// A bounded, oldest-eviction record of a session's `TerminalFrame`s, kept alongside (not instead of)
/// `TerminalCore.ReattachableFrameHost` — the host's own live-draining/detach-reattach log is unbounded
/// (out of this package's scope to change); this buffer is what a WS-B renderer reads for backlog
/// without risking unbounded memory growth on a long-lived pane. Frames are always delivered in
/// `sequence` order by `PTYSession.readAll`, so eviction from the front is always the OLDEST frame.
public final class ScrollbackBuffer: @unchecked Sendable {
  private let cap: ScrollbackCap
  private let lock = NSLock()
  private var frames: [TerminalFrame] = []
  private var totalBytes = 0

  public init(cap: ScrollbackCap = ScrollbackCap()) {
    self.cap = cap
  }

  /// Append one frame, then evict the oldest frames until the buffer is back within `cap.maxBytes`. A
  /// single frame larger than the whole cap still leaves that one frame in the buffer (evicting
  /// everything else) rather than silently dropping the newest data.
  public func append(_ frame: TerminalFrame) {
    lock.lock()
    defer { lock.unlock() }
    frames.append(frame)
    totalBytes += frame.bytes.count
    while totalBytes > cap.maxBytes, frames.count > 1 {
      totalBytes -= frames.removeFirst().bytes.count
    }
  }

  /// The retained frames, oldest first, in original sequence order.
  public var snapshot: [TerminalFrame] {
    lock.lock()
    defer { lock.unlock() }
    return frames
  }

  /// The retained frames after `sequence` (every retained frame when nil), oldest first, and whether
  /// frames after `sequence` were evicted before this read (the reader missed output). The signals
  /// service (core-three I1b #1) reads a pane's output this way, at its own pace.
  public func frames(after sequence: UInt64?) -> (frames: [TerminalFrame], missedFrames: Bool) {
    lock.lock()
    defer { lock.unlock() }
    let wanted = sequence.map { $0 &+ 1 } ?? 0
    var low = 0
    var high = frames.count
    while low < high {
      let middle = (low + high) / 2
      if frames[middle].sequence < wanted { low = middle + 1 } else { high = middle }
    }
    let newer = Array(frames[low...])
    let missed = newer.first.map { $0.sequence > wanted } ?? false
    return (newer, missed)
  }

  /// The current total retained byte count (test/inspection aid).
  public var currentByteCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return totalBytes
  }
}
