import AgentSignalsCore
import Foundation
import SessionPaneCore

/// A `SessionPane` as AgentSignalsCore's monitor reads it (core-three I1b #1): its scrollback's frames
/// with their wall-clock times, and its process's exit. Writing is `PaneInjector`'s alone.
struct SessionPaneOutput: PaneOutputSource {
  let pane: SessionPane

  func output(after cursor: UInt64?) -> PaneOutput {
    let (frames, missed) = pane.scrollback.frames(after: cursor)
    let clock = WallClock()
    return PaneOutput(
      frames: frames.map { PaneOutput.Frame(sequence: $0.sequence, bytes: $0.bytes, at: clock.date(ofNanos: $0.monotonicNanoseconds)) },
      missedFrames: missed)
  }

  var exitedAt: Date? {
    pane.activity.snapshot().exitedAtNanos.map { WallClock().date(ofNanos: $0) }
  }

  var confirmedExitAt: Date? {
    let snapshot = pane.activity.snapshot()
    guard let stamp = snapshot.exitedAtNanos else { return nil }
    switch snapshot.exit {
    case .code?, .signal?: return WallClock().date(ofNanos: stamp)
    case .unknown?, nil: return nil
    }
  }

  /// When the pane's process started.
  var launchedAt: Date {
    WallClock().date(ofNanos: pane.activity.snapshot().launchedAtNanos)
  }
}

/// `PaneClock` stamps (monotonic) as wall-clock time, both clocks read once.
private struct WallClock {
  let nanos = PaneClock.nowNanos()
  let now = Date()

  func date(ofNanos stamp: UInt64) -> Date {
    now.addingTimeInterval(-(nanos > stamp ? Double(nanos - stamp) / 1_000_000_000 : 0))
  }
}
