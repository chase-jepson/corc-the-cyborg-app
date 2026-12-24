import CoreFoundation
import Foundation
import TerminalCore

/// One main-run-loop budget shared by shell views. A busy shell gets one frame per rotation
/// while another shell is ready. The producer only publishes offsets into its pane's frame log.
public final class ShellFrameScheduler: @unchecked Sendable {
  public static let shared = ShellFrameScheduler()
  private let lock = NSLock()
  private var ready: [ShellFrameDrain] = []
  private var scheduled = false
  private let now: @Sendable () -> TimeInterval
  private let wake: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
  private let budget: TimeInterval
  private let wakeAfterContention: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

  public convenience init() {
    self.init(budget: 0.003, now: { ProcessInfo.processInfo.systemUptime }, wake: { action in
      RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { action() } }
      CFRunLoopWakeUp(CFRunLoopGetMain())
    }, wakeAfterContention: { action in
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1)) { action() }
    })
  }

  init(budget: TimeInterval, now: @escaping @Sendable () -> TimeInterval,
    wake: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void,
    wakeAfterContention: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void) {
    self.budget = budget
    self.now = now
    self.wake = wake
    self.wakeAfterContention = wakeAfterContention
  }

  fileprivate func hand(_ range: Range<Int>, to drain: ShellFrameDrain) {
    guard !range.isEmpty else { return }
    let needsWake = lock.withLock {
      guard !drain.cancelled else { return false }
      if let pending = drain.pending {
        precondition(pending.upperBound == range.lowerBound)
        drain.pending = pending.lowerBound..<range.upperBound
      } else {
        drain.pending = range
        ready.append(drain)
      }
      guard !scheduled else { return false }
      scheduled = true
      return true
    }
    if needsWake { requestTurn() }
  }

  fileprivate func cancel(_ drain: ShellFrameDrain) {
    lock.withLock {
      drain.cancelled = true
      drain.pending = nil
      ready.removeAll { $0 === drain }
    }
  }

  private func requestTurn() {
    wake { [weak self] in self?.turn() }
  }

  @MainActor private func turn() {
    let deadline = now() + budget
    var busy: [ShellFrameDrain] = []
    var madeProgress = false
    repeat {
      let work: (ShellFrameDrain, Range<Int>)? = lock.withLock {
        guard !ready.isEmpty else { return nil }
        let drain = ready.removeFirst()
        return drain.pending.map { (drain, $0) }
      }
      guard let (drain, range) = work else { break }
      if drain.consumeFirst(in: range) {
        madeProgress = true
        lock.withLock {
          // SwiftTerm callbacks may synchronously tear down a pane.
          guard let pending = drain.pending else { return }
          let next = pending.lowerBound + 1
          if next < pending.upperBound {
            drain.pending = next..<pending.upperBound
            ready.append(drain)
          } else {
            drain.pending = nil
          }
        }
      } else {
        // Don't spin on the producer lock or delay the next ready pane.
        busy.append(drain)
      }
    } while now() < deadline
    let needsWake = lock.withLock {
      ready.append(contentsOf: busy.filter { !$0.cancelled })
      scheduled = !ready.isEmpty
      return scheduled
    }
    if needsWake {
      if madeProgress || busy.isEmpty { requestTurn() }
      else { wakeAfterContention { [weak self] in self?.turn() } }
    }
  }
}

/// A single attachment. The scheduler's lock owns its pending offsets; only the main thread
/// reads and releases the bounded prefix, or feeds the real terminal one original frame.
public final class ShellFrameDrain: @unchecked Sendable {
  private let scheduler: ShellFrameScheduler
  private let read: @Sendable (Range<Int>, Int) -> [TerminalFrame]?
  private let feed: @MainActor @Sendable (TerminalFrame) -> Void
  fileprivate var pending: Range<Int>?
  fileprivate var cancelled = false
  @MainActor private var prefix: ArraySlice<TerminalFrame> = []
  /// A synchronous feed owns this frame even if its own terminal reply closes the view reentrantly.
  @MainActor public private(set) var ownedThrough: UInt64?

  public init(scheduler: ShellFrameScheduler = .shared,
    read: @escaping @Sendable (Range<Int>, Int) -> [TerminalFrame]?,
    feed: @escaping @MainActor @Sendable (TerminalFrame) -> Void) {
    self.scheduler = scheduler
    self.read = read
    self.feed = feed
  }

  /// The host calls this under its lock, after recording the original handoff.
  public func handed(_ offsets: Range<Int>) { scheduler.hand(offsets, to: self) }

  @MainActor public func cancel() {
    scheduler.cancel(self)
    prefix = []
  }

  @MainActor fileprivate func consumeFirst(in offsets: Range<Int>) -> Bool {
    if prefix.isEmpty {
      guard let frames = read(offsets, 8) else { return false }
      precondition(!frames.isEmpty)
      prefix = frames[...]
    }
    let frame = prefix.removeFirst()
    ownedThrough = frame.sequence
    feed(frame)
    return true
  }
}
