import Foundation

/// A pane's PTY output and process, as `AgentPaneMonitor` reads them. The App adapts its
/// `SessionPane` (scrollback frames with their wall-clock times, the activity's exit); tests use fakes.
public protocol PaneOutputSource: Sendable {
  /// The output after frame `cursor` (all of it when nil), oldest first.
  func output(after cursor: UInt64?) -> PaneOutput
  /// When the pane's process exited; nil while it runs.
  var exitedAt: Date? { get }
  /// An exit confirmed by reaping the child, as opposed to a PTY read failure whose process
  /// termination could not be established. Only this permits an N3 diagnostic.
  var confirmedExitAt: Date? { get }
}

public extension PaneOutputSource {
  /// Fakes and older adapters give no positive reap proof unless they supply it explicitly.
  var confirmedExitAt: Date? { nil }
}

public struct PaneOutput: Sendable, Equatable {
  public struct Frame: Sendable, Equatable {
    public let sequence: UInt64
    public let bytes: Data
    /// When the PTY delivered it.
    public let at: Date

    public init(sequence: UInt64, bytes: Data, at: Date) {
      self.sequence = sequence
      self.bytes = bytes
      self.at = at
    }
  }

  public let frames: [Frame]
  /// Frames after the cursor were lost before this read.
  public let missedFrames: Bool

  public init(frames: [Frame], missedFrames: Bool) {
    self.frames = frames
    self.missedFrames = missedFrames
  }
}

/// The rotation hold, the input lock and the wait after Plan mode of every pane, by pane id (review-i1b B2, B10). The signals
/// service sets them; every monitor and every write in progress reads them here, so a hold set before
/// a pane is watched, or kept while its monitor is made again, is never lost.
public final class PaneAutomationHolds: @unchecked Sendable {
  private let lock = NSLock()
  private var rotationHolds: Set<UUID> = []
  private var inputLocks: Set<UUID> = []
  private var subAgentDoubtPasses: Set<UUID> = []
  private var planModeWaits: Set<UUID> = []

  public init() {}

  /// The pass on a sub-agent doubt ends with the hold: it is that rotation's alone.
  public func setRotationHold(_ isHeld: Bool, pane: UUID) {
    lock.withLock {
      if isHeld { rotationHolds.insert(pane) } else { rotationHolds.remove(pane); subAgentDoubtPasses.remove(pane) }
    }
  }

  /// The owner's Rotate Anyway passed a Codex sub-agent Corc can't tell has ended (CX8), for this rotation's handoff request.
  public func passSubAgentDoubt(pane: UUID) {
    _ = lock.withLock { subAgentDoubtPasses.insert(pane) }
  }

  public func isSubAgentDoubtPassed(pane: UUID) -> Bool {
    lock.withLock { subAgentDoubtPasses.contains(pane) }
  }

  public func setInputLock(_ isLocked: Bool, pane: UUID) {
    lock.withLock {
      if isLocked { inputLocks.insert(pane) } else { inputLocks.remove(pane) }
    }
  }

  /// The rotation coordinator's `waitingAfterPlanMode`, as the pane's writes read it (CX8). It starts and ends with that wait, and it is no state of its own.
  public func setPlanModeWait(_ isWaiting: Bool, pane: UUID) {
    lock.withLock {
      if isWaiting { planModeWaits.insert(pane) } else { planModeWaits.remove(pane) }
    }
  }

  public func holds(of pane: UUID) -> (isRotationHold: Bool, isInputLocked: Bool, isPlanModeWait: Bool) {
    lock.withLock { (rotationHolds.contains(pane), inputLocks.contains(pane), planModeWaits.contains(pane)) }
  }
}
