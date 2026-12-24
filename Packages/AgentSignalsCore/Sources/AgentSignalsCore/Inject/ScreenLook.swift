import Foundation

/// The record of a write the screen rule held (lane-prec, blocker 4): what the last look the guard decided
/// on showed, how the wait went, and what the give-up's own look saw right after — enough to name the
/// cause from one live miss. Counts, flags, enums and geometry only: never a row's text, never the
/// message. It goes with the outcome (`AutomationWriteOutcome.uncertain`) into the message ledger's
/// `uncertain` event (`facts`).
///
/// How to read it: take the rows in order; the first that fits names the cause. The splitter first — the
/// view's own feed, read with the rows under one lock (`ViewFeed`) — then what the screen held.
///
/// | # | The facts | The cause |
/// |---|---|---|
/// | 1 | `framesInFlight` > 0 and `msOldestFrameInFlight` > 50 | a late feed: Corc's hop from the read thread to the view was slow |
/// | 2 | `framesInFlight` > 0 and `msOldestFrameInFlight` ≤ 50 | frames in transit: go to row 3 |
/// | 3 | `afterHoldReading` ≠ `reading` | the screen settled just after the last look: Claude drew late |
/// | 4 | `framesInFlight` 0 and `framesReadSinceWrite` 0 | Claude drew nothing since write 1a |
/// | 5 | `framesInFlight` 0, `framesReadSinceWrite` > 0, `screenHasLine`, a sub-reason (`seen.unseen`) | what the screen really showed: `caretInsideText` is a click, then `caretPastText`, `markIsText`, `redrawing`, `noBox`; this is not a "misread" |
/// | 6 | no `screenHasLine`, `boxHasMarker` | old or stray cells in the rows: the line is drawn, but the rows as read are not it (blocker 4's live miss was old cells past a narrowed pane's edge, now cut by `TerminalScreenRows`); replay the PTY tap |
/// | 7 | no `screenHasLine`, no `boxHasMarker` | no echo of the write on the screen: another layout, a dialog |
///
/// `framesReadSinceWrite` / `framesFedSinceWrite` count from the look right before write 1a to the last
/// look, both sides at the same moment. The monitor's own counts (`outputTextBytesSinceWrite`,
/// `outputReadsSinceWrite`) come from the drain right after the last look and count only visible output:
/// for scale, not for the split. `afterHold` is the give-up's own look, right after the hold.
public struct ScreenLook: Sendable, Equatable {
  /// The wait that held: the line's (before write 1b) or the whole write's (before the Enter).
  public let part: ScreenEcho.Part
  /// What the last look read, and for `notShown` which check spoke.
  public let seen: ScreenEcho.Look
  public let box: ScreenEcho.BoxFacts
  /// The box right before write 1a; nil when the pane had no screen then.
  public let before: ScreenEcho.Before?
  public let cursorRow: Int
  public let cursorColumn: Int
  public let isCursorVisible: Bool
  public let isAlternateScreen: Bool
  public let isRedrawing: Bool
  public let screenRows: Int
  /// The view at the last look; nil when the screen's reader gave none.
  public let view: ViewFacts?
  /// Bytes, and frames, the view took — and frames the reader handed it — from the look right before write
  /// 1a to the last look; nil without view facts at both, or when the view was made again in between.
  public let viewBytesSinceWrite: UInt64?
  public let framesReadSinceWrite: UInt64?
  public let framesFedSinceWrite: UInt64?
  /// The looks of the wait that held, its first included, by what each read (`WaitTally.readings`), and
  /// the milliseconds from write 1a's start to the first of them whose screen showed the line anywhere.
  public let looks: Int
  public let readings: [String: Int]
  public let msToLineOnScreen: Int?
  /// For the Enter wait's record: the line's wait before write 1b, the same way (review LOW-4).
  public let lineWait: LineWait?
  /// Milliseconds from write 1a's start to the last look's drain.
  public let msSinceWrite: Int
  /// The printable bytes, and the reads that showed anything, the monitor drained from the PTY since write
  /// 1a; nil if its counts went back.
  public let outputTextBytesSinceWrite: UInt64?
  public let outputReadsSinceWrite: UInt64?
  /// Milliseconds from the PTY's last visible output to the last look's drain; nil when it never showed any.
  public let msSinceOutput: Int?
  /// The give-up's own drain, right after the hold (review SHOULD-2).
  public internal(set) var afterHold: AfterHold?

  /// A wait's looks, for the record of a later wait.
  public struct LineWait: Sendable, Equatable {
    public let looks: Int
    public let readings: [String: Int]
    public let msToLineOnScreen: Int?

    public init(looks: Int, readings: [String: Int], msToLineOnScreen: Int?) {
      self.looks = looks
      self.readings = readings
      self.msToLineOnScreen = msToLineOnScreen
    }
  }

  /// What the screen read when the runner gave up, right after the hold, and the view's frames in flight.
  public struct AfterHold: Sendable, Equatable {
    /// Nil when that drain had no screen.
    public let seen: ScreenEcho.Look?
    public let framesInFlight: UInt64?
    public let msOldestFrameInFlight: Int?
    /// From the last look's drain to the give-up's.
    public let msAfterLastLook: Int

    public init(seen: ScreenEcho.Look?, framesInFlight: UInt64?, msOldestFrameInFlight: Int?, msAfterLastLook: Int) {
      self.seen = seen
      self.framesInFlight = framesInFlight
      self.msOldestFrameInFlight = msOldestFrameInFlight
      self.msAfterLastLook = msAfterLastLook
    }
  }

  public init(
    part: ScreenEcho.Part, seen: ScreenEcho.Look, box: ScreenEcho.BoxFacts, before: ScreenEcho.Before?, cursorRow: Int,
    cursorColumn: Int, isCursorVisible: Bool, isAlternateScreen: Bool, isRedrawing: Bool, screenRows: Int,
    view: ViewFacts?, viewBytesSinceWrite: UInt64?, framesReadSinceWrite: UInt64? = nil,
    framesFedSinceWrite: UInt64? = nil, looks: Int, readings: [String: Int] = [:], msToLineOnScreen: Int? = nil,
    lineWait: LineWait? = nil, msSinceWrite: Int, outputTextBytesSinceWrite: UInt64?, outputReadsSinceWrite: UInt64?,
    msSinceOutput: Int?, afterHold: AfterHold? = nil
  ) {
    self.part = part
    self.seen = seen
    self.box = box
    self.before = before
    self.cursorRow = cursorRow
    self.cursorColumn = cursorColumn
    self.isCursorVisible = isCursorVisible
    self.isAlternateScreen = isAlternateScreen
    self.isRedrawing = isRedrawing
    self.screenRows = screenRows
    self.view = view
    self.viewBytesSinceWrite = viewBytesSinceWrite
    self.framesReadSinceWrite = framesReadSinceWrite
    self.framesFedSinceWrite = framesFedSinceWrite
    self.looks = looks
    self.readings = readings
    self.msToLineOnScreen = msToLineOnScreen
    self.lineWait = lineWait
    self.msSinceWrite = msSinceWrite
    self.outputTextBytesSinceWrite = outputTextBytesSinceWrite
    self.outputReadsSinceWrite = outputReadsSinceWrite
    self.msSinceOutput = msSinceOutput
    self.afterHold = afterHold
  }

  /// The record of the last look `state` of a wait for `part`, whose looks `wait` counted (`lineWait`: the
  /// line's wait, for the Enter's). Nil when the state has no screen.
  static func of(
    _ part: ScreenEcho.Part, of write: AutomationWrite, state: InjectionPaneState, wait: WaitTally, startedAt: Date,
    mark: TerminalModeTracker.Mark, before: PaneScreen?, boxBefore: ScreenEcho.Before?, lineWait: WaitTally? = nil
  ) -> ScreenLook? {
    guard let screen = state.screen else { return nil }
    let terminal = state.signals.terminal
    // Both looks' counts, the last less the first: none when the view was made again in between.
    func since(_ count: (ViewFeed.Snapshot) -> UInt64) -> UInt64? {
      guard let now = screen.view?.feed, let then = before?.view?.feed else { return nil }
      return forward(count(now), from: count(then))
    }
    func msFromStart(_ tally: WaitTally) -> Int? {
      tally.firstLineOnScreenAt.map { milliseconds($0.timeIntervalSince(startedAt)) }
    }
    return ScreenLook(
      part: part,
      seen: ScreenEcho.look(part, of: write.injection, on: screen, takesTextBefore: write.kind == .deliverNow),
      box: ScreenEcho.boxFacts(of: write.injection, on: screen), before: boxBefore, cursorRow: screen.cursorRow,
      cursorColumn: screen.cursorColumn, isCursorVisible: screen.isCursorVisible,
      isAlternateScreen: screen.isAlternateScreen, isRedrawing: screen.isRedrawing, screenRows: screen.rows.count,
      view: screen.view, viewBytesSinceWrite: since(\.fedBytes), framesReadSinceWrite: since(\.framesHanded),
      framesFedSinceWrite: since(\.framesFed), looks: wait.looks, readings: wait.readings,
      msToLineOnScreen: msFromStart(wait),
      lineWait: lineWait.map { LineWait(looks: $0.looks, readings: $0.readings, msToLineOnScreen: msFromStart($0)) },
      msSinceWrite: milliseconds(state.now.timeIntervalSince(startedAt)),
      outputTextBytesSinceWrite: forward(terminal.visibleTextCount, from: mark.textCount),
      outputReadsSinceWrite: forward(terminal.visibleOutputCount, from: mark.count),
      msSinceOutput: terminal.lastVisibleOutputAt.map { milliseconds(state.now.timeIntervalSince($0)) })
  }

  /// This record with what the give-up's own drain `state` showed, `lastLookAt` being the last look's
  /// drain.
  func after(hold state: InjectionPaneState, of write: AutomationWrite, lastLookAt: Date) -> ScreenLook {
    var held = self
    let feed = state.screen?.view?.feed
    held.afterHold = AfterHold(
      seen: state.screen.map {
        ScreenEcho.look(part, of: write.injection, on: $0, takesTextBefore: write.kind == .deliverNow)
      },
      framesInFlight: feed?.framesInFlight,
      msOldestFrameInFlight: feed?.secondsOldestInFlight.map(Self.milliseconds),
      msAfterLastLook: Self.milliseconds(state.now.timeIntervalSince(lastLookAt)))
    return held
  }

  /// `count` less `start`; nil when the count went back (a counter made again).
  private static func forward(_ count: UInt64, from start: UInt64) -> UInt64? {
    count >= start ? count - start : nil
  }

  static func milliseconds(_ seconds: TimeInterval) -> Int {
    guard seconds.isFinite else { return 0 }
    return Int((seconds * 1000).rounded())
  }
}
