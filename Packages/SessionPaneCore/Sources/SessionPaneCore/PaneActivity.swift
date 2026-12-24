import Darwin
import Foundation
import TerminalCore

/// How a pane's child process ended. `.unknown` means the read loop ended but the child could not be
/// reaped (a `readAll` throw) — it is still over, we just cannot say how.
public enum PaneExit: Sendable, Equatable {
  case code(Int32)
  case signal(Int32)
  case unknown

  public init(_ termination: PTYTermination) {
    switch termination.reason {
    case .exit: self = .code(termination.status)
    case .uncaughtSignal: self = .signal(termination.status)
    }
  }
}

/// The monotonic clock every `TerminalFrame.monotonicNanoseconds` is stamped with, so launch time, last
/// output, and "now" are all on one clock.
public enum PaneClock {
  public static func nowNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
}

/// A point-in-time copy of a pane's activity, safe to hand to pure classifiers.
public struct PaneActivitySnapshot: Sendable, Equatable {
  public let launchedAtNanos: UInt64
  public let lastOutputAtNanos: UInt64?
  public let exit: PaneExit?
  /// When the exit was recorded (same clock), nil while running.
  public let exitedAtNanos: UInt64?

  public init(
    launchedAtNanos: UInt64, lastOutputAtNanos: UInt64? = nil, exit: PaneExit? = nil,
    exitedAtNanos: UInt64? = nil
  ) {
    self.launchedAtNanos = launchedAtNanos
    self.lastOutputAtNanos = lastOutputAtNanos
    self.exit = exit
    self.exitedAtNanos = exitedAtNanos
  }
}

/// Lock-guarded record of one pane's activity: when it launched, when it last printed, and how it
/// ended. Written by the pane's drain thread, read by the UI tick.
///
/// A quiet pane (quiet for the idle threshold, so it reads Waiting or Idle) wakes only on SUSTAINED
/// visible output: output in at least `sustainedBucketCount` of the last `sustainWindowBuckets`
/// quarter-second buckets. Live captures (2026-09-29): busy Claude redraws its spinner every
/// 100–120 ms (longest gap 0.46 s) and busy Codex every 34–103 ms, while an idle TUI's own redraws are
/// one-offs — Claude's "Image in clipboard" hint is drawn once and erased once, 8 s apart. A pane that
/// really starts working reads Working up to ~1 s later. A pane that is already Working counts every
/// visible frame, so going quiet is detected exactly as before.
public final class PaneActivity: @unchecked Sendable {
  /// How long after a resize the pane's output is treated as a redraw, not work.
  public static let resizeRedrawWindowNanos: UInt64 = 1_000_000_000
  /// How long after a focus report a QUIET pane's output is treated as a redraw, not work. Live,
  /// Claude drew its clipboard hint 1.018 s after a focus-in. A Working pane keeps counting its output.
  public static let focusRedrawWindowNanos: UInt64 = 1_500_000_000
  /// How long after a key Chase types the child's output is its echo, not work. Live (2026-09-30), idle
  /// Claude echoed a key in 1.3–26 ms and idle Codex in 21–26 ms. Kept short so it never hides a busy
  /// agent: typing at 8 keys a second still leaves some of its ~110 ms redraws counted.
  public static let echoWindowNanos: UInt64 = 100_000_000
  /// The same for a QUIET pane, ten times the slowest echo seen: there a late echo could add up to a
  /// false wake while Chase types. A key that really starts work (a "1" answering a prompt) still wakes
  /// the pane once its output is sustained past this.
  public static let quietEchoWindowNanos: UInt64 = 250_000_000
  public static let sustainBucketNanos: UInt64 = 250_000_000
  /// 1.5 s of buckets.
  public static let sustainWindowBuckets: UInt64 = 6
  public static let sustainedBucketCount = 3

  private let lock = NSLock()
  private let launchedAtNanos: UInt64
  /// Quiet this long, the pane reads Waiting/Idle (`PaneStatusClassifier`).
  private let quietThresholdNanos: UInt64
  private var lastOutputAtNanos: UInt64?
  private var exit: PaneExit?
  private var exitedAtNanos: UInt64?
  /// Set by a resize: ALL output until then is a redraw.
  private var ignoreOutputThroughNanos: UInt64?
  /// Set by a focus report: a quiet pane's output until then is a redraw. Kept apart from the resize
  /// deadline so it never hides a Working pane's output.
  private var focusRedrawThroughNanos: UInt64?
  /// When Chase last pressed a key other than Return: output just after it is its echo. Return clears
  /// it — what follows a sent prompt is the agent working.
  private var lastKeyAtNanos: UInt64?
  /// Buckets (`sustainBucketNanos`) of the quiet pane's recent visible output.
  private var quietOutputBuckets: Set<UInt64> = []
  private var scanner = VisibleOutputScanner()

  public init(
    launchedAtNanos: UInt64 = PaneClock.nowNanos(),
    quietThresholdNanos: UInt64 = PaneStatusClassifier.defaultIdleThresholdNanos
  ) {
    self.launchedAtNanos = launchedAtNanos
    self.quietThresholdNanos = quietThresholdNanos
  }

  /// Keeps the newest stamp — frames arrive in order, but never let a late call move it backwards.
  /// Output inside a resize's redraw window is ignored (see `recordResize`), and so is the echo of a
  /// key Chase typed (see `recordInput`). A quiet pane's output is also ignored inside a focus report's
  /// window, and otherwise only counts once it is sustained.
  public func recordOutput(atNanos nanos: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    if let ignoreOutputThroughNanos, nanos <= ignoreOutputThroughNanos { return }
    let isQuiet = isQuiet(at: nanos)
    if isEcho(at: nanos, isQuiet: isQuiet) { return }
    if isQuiet {
      if let focusRedrawThroughNanos, nanos <= focusRedrawThroughNanos { return }
      guard isSustained(addingOutputAt: nanos) else { return }
    }
    quietOutputBuckets = []
    lastOutputAtNanos = max(lastOutputAtNanos ?? nanos, nanos)
  }

  /// Records a frame of child output — but only if it can change the screen. An idle TUI answers
  /// focus reports with cursor/SGR/mode-only bytes (see `VisibleOutputScanner`); that is not work.
  public func recordOutput(_ bytes: Data, atNanos nanos: UInt64) {
    lock.lock()
    let isVisible = scanner.changesVisibleText(bytes)
    lock.unlock()
    guard isVisible else { return }
    recordOutput(atNanos: nanos)
  }

  /// Records input sent to the child. A focus report makes an idle TUI redraw — Claude shows its
  /// clipboard hint — so a quiet pane's output up to `focusRedrawWindowNanos` later is not activity.
  /// Anything Chase types ends that window: the reply to a waiting agent starts real work.
  ///
  /// A key Chase types (not Return) is echoed: the output just after it (`echoWindowNanos`, or
  /// `quietEchoWindowNanos` while the pane is quiet) is not activity. So a prompt typed but not sent
  /// never makes a Waiting agent read Working — and go Waiting, with a banner, again (QA 2026-09-30).
  public func recordInput(_ bytes: Data, atNanos nanos: UInt64 = PaneClock.nowNanos()) {
    let bytes = PaneInputBytes.sevenBit(bytes)
    lock.lock()
    defer { lock.unlock() }
    if PaneInputBytes.containsFocusReport(bytes) {
      focusRedrawThroughNanos = max(focusRedrawThroughNanos ?? 0, nanos + Self.focusRedrawWindowNanos)
    } else if PaneInputBytes.isTyped(bytes) {
      focusRedrawThroughNanos = nil
      lastKeyAtNanos = PaneInputBytes.isSubmit(bytes) ? nil : nanos
    } else if PaneInputBytes.isEscapeKey(bytes) {
      lastKeyAtNanos = nanos
    }
  }

  /// The first recorded exit wins; a child only ends once.
  public func recordExit(_ exit: PaneExit, atNanos nanos: UInt64 = PaneClock.nowNanos()) {
    lock.lock()
    defer { lock.unlock() }
    guard self.exit == nil else { return }
    self.exit = exit
    exitedAtNanos = nanos
  }

  /// Records an app-caused resize (grid layout, Grid ↔ Single, window size). The child redraws on the
  /// SIGWINCH that follows; output up to `resizeRedrawWindowNanos` later is not activity.
  public func recordResize(atNanos nanos: UInt64 = PaneClock.nowNanos()) {
    ignoreOutput(through: nanos + Self.resizeRedrawWindowNanos)
  }

  public func snapshot() -> PaneActivitySnapshot {
    lock.lock()
    defer { lock.unlock() }
    return PaneActivitySnapshot(
      launchedAtNanos: launchedAtNanos, lastOutputAtNanos: lastOutputAtNanos, exit: exit,
      exitedAtNanos: exitedAtNanos)
  }

  private func ignoreOutput(through nanos: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    ignoreOutputThroughNanos = max(ignoreOutputThroughNanos ?? 0, nanos)
  }

  /// Output within the echo window of the last key Chase typed. Lock held.
  private func isEcho(at nanos: UInt64, isQuiet: Bool) -> Bool {
    guard let lastKeyAtNanos, nanos >= lastKeyAtNanos else { return false }
    return nanos - lastKeyAtNanos <= (isQuiet ? Self.quietEchoWindowNanos : Self.echoWindowNanos)
  }

  /// Quiet for the idle threshold at `nanos`: the pane reads Waiting or Idle. Lock held.
  private func isQuiet(at nanos: UInt64) -> Bool {
    let quietSince = lastOutputAtNanos ?? launchedAtNanos
    return nanos > quietSince && nanos - quietSince >= quietThresholdNanos
  }

  /// Adds a quiet pane's output at `nanos`; true once its recent output is sustained. Lock held.
  private func isSustained(addingOutputAt nanos: UInt64) -> Bool {
    let bucket = nanos / Self.sustainBucketNanos
    quietOutputBuckets = quietOutputBuckets.filter { $0 + Self.sustainWindowBuckets > bucket }.union([bucket])
    return quietOutputBuckets.count >= Self.sustainedBucketCount
  }
}
