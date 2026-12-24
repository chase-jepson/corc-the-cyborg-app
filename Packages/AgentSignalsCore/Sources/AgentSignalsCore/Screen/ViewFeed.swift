import Foundation

/// The frames a pane's view was handed and the frames it took, in one unit and read at one moment
/// (lane-prec review SHOULD-1). The reader thread hands each PTY frame to the view by a hop to the main
/// queue: `handed` is counted in the sink, before the hop; `fed` when the view takes it, after. A look
/// reads both under one lock (`snapshot`): frames in flight are frames read from the PTY that the view had
/// not taken when its rows were read — however little they draw (a cursor move, the end of synchronized
/// output), and whatever the drain after the look saw. Zero in flight means the view held every frame read
/// so far. Thread-safe.
public final class ViewFeed: @unchecked Sendable {
  /// What a look saw of the feed.
  public struct Snapshot: Sendable, Equatable {
    public let framesHanded: UInt64
    public let framesFed: UInt64
    /// Every byte the view took.
    public let fedBytes: UInt64
    /// Seconds from the view's last feed to the look; nil when nothing was fed yet.
    public let secondsSinceFed: TimeInterval?
    /// Seconds the oldest frame handed and not yet taken had waited at the look; nil when none waits.
    public let secondsOldestInFlight: TimeInterval?
    /// The number of the newest PTY frame the view took (`TerminalFrame.sequence`); nil before the first, or when the reader doesn't say.
    public let fedSequence: UInt64?

    public var framesInFlight: UInt64 { framesHanded >= framesFed ? framesHanded - framesFed : 0 }

    public init(
      framesHanded: UInt64, framesFed: UInt64, fedBytes: UInt64, secondsSinceFed: TimeInterval?,
      secondsOldestInFlight: TimeInterval?, fedSequence: UInt64? = nil
    ) {
      self.framesHanded = framesHanded
      self.framesFed = framesFed
      self.fedBytes = fedBytes
      self.secondsSinceFed = secondsSinceFed
      self.secondsOldestInFlight = secondsOldestInFlight
      self.fedSequence = fedSequence
    }
  }

  private let lock = NSLock()
  private var handed: UInt64 = 0
  private var fed: UInt64 = 0
  private var fedBytes: UInt64 = 0
  private var fedSequence: UInt64?
  private var lastFedAt: TimeInterval?
  /// When each frame in flight was handed, oldest first, from `head` on: the main queue feeds in order.
  private var handedAt: [TimeInterval] = []
  /// Initial replay ranges can share a single timestamp. Regular live frames keep one Double each.
  private var extraAtIndex: [Int: Int] = [:]
  private var head = 0

  public init() {}

  /// The reader thread handed a frame to the view at `uptime`.
  public func handed(at uptime: TimeInterval) { handed(count: 1, at: uptime) }

  /// The complete initial log range became available at this instant. Retain one timestamp
  /// until the renderer has taken every frame in that range.
  public func handed(count: Int, at uptime: TimeInterval) {
    precondition(count > 0)
    lock.withLock {
      handed &+= UInt64(count)
      if count > 1 { extraAtIndex[handedAt.count] = count - 1 }
      handedAt.append(uptime)
    }
  }

  /// The view took the oldest frame in flight at `uptime`, `bytes` of it (0 when the view was gone and the
  /// frame was dropped).
  public func took(bytes: Int, at uptime: TimeInterval) {
    lock.withLock {
      fed &+= 1
      if bytes > 0 {
        fedBytes &+= UInt64(bytes)
        lastFedAt = uptime
      }
      guard head < handedAt.count else { return }
      if !extraAtIndex.isEmpty, let remaining = extraAtIndex[head] {
        extraAtIndex[head] = remaining == 1 ? nil : remaining - 1
        return
      }
      head += 1
      // Drop the taken times once they are most of the array.
      if head >= 1024, head * 2 >= handedAt.count {
        handedAt.removeFirst(head)
        if !extraAtIndex.isEmpty {
          extraAtIndex = Dictionary(uniqueKeysWithValues: extraAtIndex.map { ($0.key - head, $0.value) })
        }
        head = 0
      }
    }
  }

  /// The view took PTY frame number `sequence`. A frame goes into the scrollback a moment before it is counted as handed, so a count can't
  /// say a look holds a given frame; this number can (CX3, `MonitorInjectionPane.writeEnter`).
  public func tookFrame(sequence: UInt64) {
    lock.withLock { fedSequence = sequence }
  }

  public func snapshot(at uptime: TimeInterval) -> Snapshot {
    lock.withLock {
      Snapshot(
        framesHanded: handed, framesFed: fed, fedBytes: fedBytes, secondsSinceFed: lastFedAt.map { uptime - $0 },
        secondsOldestInFlight: head < handedAt.count ? uptime - handedAt[head] : nil, fedSequence: fedSequence)
    }
  }
}
