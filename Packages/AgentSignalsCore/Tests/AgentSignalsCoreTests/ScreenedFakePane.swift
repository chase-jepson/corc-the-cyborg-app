import Foundation
@testable import AgentSignalsCore

/// `FakeAgentPane` with a view (lane-prec): every drain is one look at a screen chosen by how many writes
/// went in — the box before write 1a, the line after it, the whole write after write 1b, drawn from a set
/// moment on (`wholeAt`). A screen may carry the view's facts (`ViewFacts`); the fake view takes
/// `fedPerWrite` bytes with each write's echo, one frame each; `inFlightAfterTheBody` more frames are handed
/// after write 1b and never taken (a late feed). Time is the inner pane's fake clock.
actor ScreenedFakePane: InjectionPane {
  let inner: FakeAgentPane
  /// The screens before write 1a, after it, and after write 1b once `wholeAt` has come.
  let screens: [PaneScreen]
  /// Bytes the view took before the write, and with each write's echo; nil: the screens carry no view facts.
  let fedBefore: UInt64?
  let fedPerWrite: UInt64
  let inFlightAfterTheBody: UInt64
  /// How long after write 1b the view draws the whole write; nil: it never does.
  private var wholeDelay: TimeInterval?
  private var wholeAt: Date?
  private var lastFedAt: Date?
  private(set) var bodyWrittenAt: Date?
  private var looksAfterTheBody: [Date] = []
  /// The looks after write 1b that a decision was made on: the give-up's drain, right before the breaker
  /// opens, left out.
  private(set) var decisionLooks: [Date] = []

  init(
    inner: FakeAgentPane, screens: [PaneScreen], fedBefore: UInt64? = nil, fedPerWrite: UInt64 = 0,
    inFlightAfterTheBody: UInt64 = 0
  ) {
    self.inner = inner
    self.screens = screens
    self.fedBefore = fedBefore
    self.fedPerWrite = fedPerWrite
    self.inFlightAfterTheBody = inFlightAfterTheBody
  }

  /// A pane at its prompt after one owner turn, quiet for 2 s, showing `screens`.
  static func ready(
    screens: [PaneScreen], wholeAfterTheBody delay: TimeInterval?, fedBefore: UInt64? = nil, fedPerWrite: UInt64 = 0,
    inFlightAfterTheBody: UInt64 = 0
  ) async throws -> ScreenedFakePane {
    let inner = try FakeAgentPane()
    try await inner.start()
    try await inner.ownerTurn()
    await inner.advance(2)
    let pane = ScreenedFakePane(
      inner: inner, screens: screens, fedBefore: fedBefore, fedPerWrite: fedPerWrite,
      inFlightAfterTheBody: inFlightAfterTheBody)
    await pane.show(wholeAfterTheBody: delay)
    return pane
  }

  func show(wholeAfterTheBody delay: TimeInterval?) {
    wholeDelay = delay
  }

  func drain() async -> InjectionPaneState {
    let state = await inner.drain()
    let writes = await inner.writes.count
    if bodyWrittenAt != nil { looksAfterTheBody.append(state.now) }
    let shown: PaneScreen
    switch writes {
    case 0: shown = screens[0]
    case 1: shown = screens[1]
    default: shown = wholeAt.map { state.now >= $0 } == true ? screens[2] : screens[1]
    }
    return InjectionPaneState(
      now: state.now, signals: state.signals, context: state.context, undrained: state.undrained,
      screen: withView(shown, writes: writes, now: state.now))
  }

  /// `screen` with the view's facts at `now`: 58x40, its PTY the same, at the buffer's top.
  private func withView(_ screen: PaneScreen, writes: Int, now: Date) -> PaneScreen {
    guard let fedBefore else { return screen }
    // 10 frames before the write, one per write's echo; the late ones handed after write 1b, never taken.
    let fed = 10 + UInt64(writes)
    let late = writes >= 2 ? inFlightAfterTheBody : 0
    let feed = ViewFeed.Snapshot(
      framesHanded: fed + late, framesFed: fed, fedBytes: fedBefore + UInt64(writes) * fedPerWrite,
      secondsSinceFed: lastFedAt.map { now.timeIntervalSince($0) },
      secondsOldestInFlight: late > 0 ? lastFedAt.map { now.timeIntervalSince($0) } : nil)
    let view = ViewFacts(
      columns: 58, rows: screen.rows.count, ptyColumns: 58, ptyRows: screen.rows.count, topVisibleRow: 0, bufferBase: 0,
      feed: feed, focus: .init(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: true))
    return PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn,
      isCursorVisible: screen.isCursorVisible, isAlternateScreen: screen.isAlternateScreen,
      isRedrawing: screen.isRedrawing, view: view)
  }

  func write(_ bytes: Data) async throws {
    try await inner.write(bytes)
    lastFedAt = await inner.now
    if await inner.writes.count == 2 {
      let now = await inner.now
      bodyWrittenAt = now
      wholeAt = wholeDelay.map { now.addingTimeInterval($0) }
    }
  }

  func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
    decisionLooks = looksAfterTheBody
    return try await inner.writeEnter(bytes, decidedAt: decidedAt)
  }

  func noteAutomationWrite(at time: Date) async { await inner.noteAutomationWrite(at: time) }
  func noteBytesWentIn() async { await inner.noteBytesWentIn() }

  func openBreaker(at time: Date, reason: String) async {
    decisionLooks = Array(looksAfterTheBody.dropLast())
    await inner.openBreaker(at: time, reason: reason)
  }

  func watchRecord(_ id: UUID, markers: [String], since: Date) async {
    await inner.watchRecord(id, markers: markers, since: since)
  }

  func endWatch(_ id: UUID) async { await inner.endWatch(id) }

  /// The write `write` into this pane, the runner on the inner pane's clock (and, Debug, telling `lookTap`
  /// of its looks).
  func run(_ write: AutomationWrite, lookTap: PtyTap? = nil) async -> AutomationWriteOutcome {
    var runner = inner.runner()
    runner.lookTap = lookTap
    return await runner.run(write, into: self, writeAhead: QuietWriteAhead())
  }
}

struct QuietWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}

extension PaneScreen {
  /// This screen with some of its facts changed: rows replaced by index, the cursor moved, a frame half
  /// drawn.
  func changing(
    rows replaced: [Int: String] = [:], cursorRow: Int? = nil, cursorColumn: Int? = nil, isRedrawing: Bool? = nil
  ) -> PaneScreen {
    var rows = rows
    for (index, row) in replaced { rows[index] = row }
    return PaneScreen(
      rows: rows, cursorRow: cursorRow ?? self.cursorRow, cursorColumn: cursorColumn ?? self.cursorColumn,
      isCursorVisible: isCursorVisible, isAlternateScreen: isAlternateScreen, isRedrawing: isRedrawing ?? self.isRedrawing,
      view: view)
  }
}
