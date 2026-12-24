import Foundation

/// Which frames' queries an adopted successor's view must not answer on its first attach (core-three
/// I1b #6, delta #10, I28; I1c's `AdoptedSuccessorReplay`, corc4's ruling). A staged successor's
/// headless terminal is its frame consumer from spawn and is never hidden, so the view's
/// `SessionPane.focus(sink:)` replays the pane's whole output and takes the consumer's place under the
/// frame host's lock.
///
/// The view drops its answers to a frame only when BOTH hold:
/// - the frame is replayed now: its sink runs on the attaching thread, inside `attaching` (the frame
///   host replays synchronously on the caller's thread). Tagged at sink-call time: a flag cleared after
///   `focus` returns would also catch a live frame the read thread delivers right after the frame
///   host's lock is released;
/// - its sequence is at or below `answeredThrough`, the last frame the headless terminal consumed. A
///   replayed frame above it landed after the headless terminal's last read: only the view can answer
///   it, or a CLI waiting on a cursor report would wait forever.
public final class FirstAttachReplay: @unchecked Sendable {
  /// The last frame the staged pane's headless terminal consumed (answered or skipped its queries).
  public let answeredThrough: UInt64
  private let lock = NSLock()
  /// The thread inside `attaching`; nil outside it.
  private var attachingThread: Thread?

  public init(answeredThrough: UInt64) {
    self.answeredThrough = answeredThrough
  }

  /// Runs `attach` — the view's `SessionPane.focus(sink:)` call — with its synchronous replay marked.
  public func attaching(_ attach: () -> Void) {
    lock.withLock { attachingThread = Thread.current }
    attach()
    lock.withLock { attachingThread = nil }
  }

  /// In the sink, for frame `sequence`: true when the headless terminal already answered it, so the
  /// view's answers to it are dropped.
  public func isAnswered(_ sequence: UInt64) -> Bool {
    sequence <= answeredThrough && isReplayedNow()
  }

  /// In the sink: true for a frame `attaching` is replaying now (on its own thread).
  public func isReplayedNow() -> Bool {
    lock.withLock { attachingThread.map { $0 === Thread.current } ?? false }
  }
}
