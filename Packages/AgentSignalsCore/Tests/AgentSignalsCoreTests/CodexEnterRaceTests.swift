import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX3, D5: the Enter race. A sub-agent's approval can show at any moment while the main thread sits at its prompt (measured:
/// `u-sub-exec`, `m-sub-mcp`), and a CR answers it: `Yes, proceed` or `Allow`. Three guards stand between the verdict and the byte, and
/// each is tested here with the overlay coming in the gap: the last look at the screen; the output gate under the lock; the window after
/// the last paste, which keeps the CR inside Codex's own 1 s delay of an exec or patch approval. A real monitor, a fake CLI (no model
/// call), a fake clock: the runner's sleeps move it, so nothing here waits.
final class CodexEnterRaceTests: XCTestCase {
  /// The test's clock.
  private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Clock.at(100)
    var now: Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
  }

  /// A fake Codex behind a pane's PTY, on the fake clock: a paste is echoed `echoDelay` after it goes in; a CR records the prompt and the
  /// turn in the rollout. Any test can add frames (the overlay's bytes).
  private final class FakeCodex: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
    let rolloutPath: String
    let clock: TestClock
    private let lock = NSLock()
    private var frames: [PaneOutput.Frame] = []
    private var dueEchoes: [(at: Date, text: String)] = []
    private var composer = ""
    private var written: [Data] = []
    var echoDelay: TimeInterval = 0
    /// What this CLI draws for a paste, in place of its own echo: Codex's cell diff sends no byte for a cell that already holds the right character (CX8j).
    var drawsPaste: (@Sendable (String) -> String)?
    /// How long a paste takes to go in, on the fake clock.
    var pasteTakes: TimeInterval = 0
    /// When the last paste's write began, and ended; when the CR went in.
    private(set) var pasteBeganAt: Date?
    private(set) var pasteEndedAt: Date?
    private(set) var enterAt: Date?
    /// Runs after each write (a test's).
    var afterWrite: (@Sendable (Data) -> Void)?
    /// A CR on `/goal resume` writes Codex's record of it.
    var isGoalRecorded = true
    /// A CR on anything else writes the prompt's record.
    var isPromptRecorded = true
    var writes: [Data] { lock.withLock { written } }
    static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    init(rolloutPath: String, clock: TestClock) {
      self.rolloutPath = rolloutPath
      self.clock = clock
    }

    func print(_ text: String) {
      lock.withLock { appendFrame(text) }
    }

    private func appendFrame(_ text: String) {
      frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(text.utf8), at: clock.now))
    }

    func record(_ type: String, _ payload: [String: Any]) throws {
      let object: [String: Any] = ["timestamp": Self.iso.format(clock.now), "type": type, "payload": payload]
      let line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
      let handle = try XCTUnwrap(FileHandle(forWritingAtPath: rolloutPath))
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(line.utf8))
    }

    func output(after cursor: UInt64?) -> PaneOutput {
      lock.withLock {
        let now = clock.now
        for echo in dueEchoes where echo.at <= now { appendFrame(echo.text) }
        dueEchoes.removeAll { $0.at <= now }
        let start = cursor.map { Int($0) + 1 } ?? 0
        return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
      }
    }

    var exitedAt: Date? { nil }

    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      let text = String(decoding: bytes, as: UTF8.self)
      if bytes != Data([0x0D]) {
        lock.withLock { pasteBeganAt = clock.now }
        clock.advance(pasteTakes)
        lock.withLock { pasteEndedAt = clock.now }
      }
      let sent: String? = lock.withLock {
        written.append(bytes)
        if bytes == Data([0x0D]) {
          enterAt = clock.now
          defer { composer = "" }
          return composer
        }
        guard text.hasPrefix("\u{1B}[200~"), text.hasSuffix("\u{1B}[201~") else { return nil }
        let pasted = String(text.dropFirst(6).dropLast(6))
        composer += pasted
        let shown = drawsPaste?(pasted) ?? MonitorInjectionPane.drawn(ofPaste: bytes)
        if echoDelay > 0 {
          dueEchoes.append((clock.now.addingTimeInterval(echoDelay), shown))
        } else {
          appendFrame(shown)
        }
        return nil
      }
      afterWrite?(bytes)
      guard let sent, !sent.isEmpty else { return }
      if sent == "/goal resume" {
        // Codex's own record of the command, and the goal's own turn (r08). `isGoalRecorded` off: a CLI that took the Enter and wrote no such record.
        guard isGoalRecorded else { return }
        try record(
          "response_item",
          ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<codex_internal_context source=\"user_goal\">x"]], "internal_chat_message_metadata_passthrough": ["content_item_kinds": ["user.goal"]]])
        return try record("event_msg", ["type": "task_started", "turn_id": "t3", "root_turn_id": "t3", "model_context_window": 258_400])
      }
      guard isPromptRecorded else { return }
      try record("event_msg", ["type": "task_started", "turn_id": "t2", "root_turn_id": "t2", "model_context_window": 258_400])
      try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": sent]]])
    }
  }

  /// The pane as the runner drives it, with a word of when `writeEnter` begins: the verdict is made, and the byte hasn't gone.
  private struct RacePane: InjectionPane {
    let inner: MonitorInjectionPane
    let lastLook: LastLook

    func drain() async -> InjectionPaneState { await inner.drain() }
    func write(_ bytes: Data) async throws { try await inner.write(bytes) }
    func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
      lastLook.begin()
      defer { lastLook.end() }
      return try await inner.writeEnter(bytes, decidedAt: decidedAt)
    }
    func noteAutomationWrite(at time: Date) async { await inner.noteAutomationWrite(at: time) }
    func noteBytesWentIn() async { await inner.noteBytesWentIn() }
    func openBreaker(at time: Date, reason: String) async { await inner.openBreaker(at: time, reason: reason) }
    func noteWriteLeftInBox(_ kind: WriteKind, at time: Date) async { await inner.noteWriteLeftInBox(kind, at: time) }
    func watchRecord(_ id: UUID, markers: [String], since: Date) async { await inner.watchRecord(id, markers: markers, since: since) }
    func endWatch(_ id: UUID) async { await inner.endWatch(id) }
  }

  /// What the screen shows. `lastLooks` counts the looks `writeEnter` made; a test decides what each sees.
  private final class LastLook: @unchecked Sendable {
    private let lock = NSLock()
    private var isInEnter = false
    private var count = 0
    var atLastLook: (@Sendable (Int) -> PaneScreen?)?
    var everyOtherLook: PaneScreen?
    /// Runs at each look outside `writeEnter` (a stall, a test's).
    var atOtherLook: (@Sendable () -> Void)?

    func begin() { lock.withLock { isInEnter = true } }
    func end() { lock.withLock { isInEnter = false } }
    var lastLooks: Int { lock.withLock { count } }

    func screen() -> PaneScreen? {
      let index: Int? = lock.withLock {
        guard isInEnter else { return nil }
        count += 1
        return count
      }
      if let index, let atLastLook { return atLastLook(index) }
      if index == nil { atOtherLook?() }
      return everyOtherLook
    }
  }

  /// The limit continue's own switch, as Settings holds it.
  private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool {
      get { lock.withLock { value } }
      set { lock.withLock { value = newValue } }
    }
  }

  /// The session index's read takes 1.5 s while on: a stuck disk (round E, MED-D).
  final class SlowRead: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
      get { lock.withLock { value } }
      set { lock.withLock { value = newValue } }
    }
  }

  private static let titledThreadID = "00000000-0000-4000-8000-00000000e1a1"

  private struct Stage {
    let clock: TestClock
    let cli: FakeCodex
    let monitor: AgentPaneMonitor
    let look: LastLook
    let pane: RacePane
    let folder: TempFolder
    let main: PaneScreen
  }

  private struct WriteAhead: AutomationWriteAhead {
    func typing(_ write: AutomationWrite) async throws {}
    func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
  }

  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func screen(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: CodexApprovalShapesTests.cx3Path)
  }

  /// A Codex pane at its prompt: one turn ended 5 s ago, its output quiet, the screen on its main input box, Codex writes on.
  private func stage(
    echoDelay: TimeInterval = 0, withFirstTurn: Bool = true, provider: Provider = .codex, limitContinue: LimitContinueClearance? = nil, limitSwitch: Switch? = nil,
    cwd: String = "/private/tmp/x", titled title: String? = nil, slowIndex: SlowRead? = nil
  ) throws -> Stage {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    // A titled thread: its rollout in Codex's own layout, so its name comes from the session index beside it, read through `slowIndex` (round E).
    var rollout = folder.path("rollout.jsonl")
    if let title {
      let day = folder.path("sessions/2026/11/12")
      try FileManager.default.createDirectory(atPath: day, withIntermediateDirectories: true)
      rollout = day + "/rollout-2026-11-12T03-00-00-\(Self.titledThreadID).jsonl"
      try folder.write("session_index.jsonl", #"{"id":"\#(Self.titledThreadID)","thread_name":"\#(title)","updated_at":"2026-11-12T03:00:00.000000Z"}"# + "\n")
    }
    try Data().write(to: URL(fileURLWithPath: rollout))
    let clock = TestClock()
    let cli = FakeCodex(rolloutPath: rollout, clock: clock)
    cli.echoDelay = echoDelay
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: provider == .codex ? .codexPersonal : .claudePersonal,
      spoolPath: folder.path("signals.jsonl"), launchedAt: clock.now.addingTimeInterval(-60), launchVersion: "0.164.0",
      expectsStatusLine: false)
    let files = CodexThreadFiles(open: { path in
      if let slowIndex, slowIndex.isOn, path.hasSuffix("session_index.jsonl") { Thread.sleep(forTimeInterval: 1.5) }
      return CodexThreadFiles.openOnDisk(path)
    })
    let monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: cli,
      spool: SharedSpool(path: folder.path("signals.jsonl"), rolledPath: folder.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now }, codexFiles: files)
    try cli.record("session_meta", ["id": title == nil ? "r1" : Self.titledThreadID, "cwd": cwd, "cli_version": "0.164.0"])
    if withFirstTurn {
      try cli.record("event_msg", ["type": "task_started", "turn_id": "t1", "root_turn_id": "t1", "model_context_window": 258_400])
      try cli.record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "hello"]]])
      try cli.record(
        "event_msg",
        ["type": "token_count", "info": ["model_context_window": 258_400, "last_token_usage": ["total_tokens": 1_000]], "rate_limits": NSNull()])
      try cli.record("event_msg", ["type": "task_complete", "turn_id": "t1", "last_agent_message": "Done."])
    }
    cli.print("\u{1B}[?2004h› Ask Codex to do anything")
    monitor.followCLIFile(rollout, recordsFrom: clock.now.addingTimeInterval(-1))
    monitor.waitForCodexThreadReads()
    if title != nil {
      _ = monitor.poll()
      monitor.waitForCodexThreadReads()
    }
    clock.advance(5)
    let look = LastLook()
    var main = try screen("m-box-pasted")
    // A titled thread's ordinary whole row ends in its name: it reads as main only on that name.
    if let title { main = main.replacing([main.rows.count - 2: "  GPT-6-Luna low · /private/tmp/corc-cx/cx3/repo · \(title)"]) }
    look.everyOtherLook = main
    let support: @Sendable () -> SignalSupport = {
      SignalSupport(isCodexWriteEnabled: true, isCodexLimitContinueEnabled: limitSwitch?.isOn ?? false)
    }
    let inner = MonitorInjectionPane(
      monitor: monitor, writer: cli, support: { support() }, arbiter: { .granted }, limitContinue: limitContinue, screen: { look.screen() })
    return Stage(
      clock: clock, cli: cli, monitor: monitor, look: look, pane: RacePane(inner: inner, lastLook: look), folder: folder, main: main)
  }

  private func run(_ stage: Stage, _ write: AutomationWrite? = nil) async throws -> AutomationWriteOutcome {
    let clock = stage.clock
    let runner = PaneInjectionRunner { clock.advance($0) }
    return await runner.run(try write ?? messageWrite(), into: stage.pane, writeAhead: WriteAhead())
  }

  private static let carriageReturn = Data([0x0D])

  /// A screen's rows with frames on their way to the view.
  private func withFramesInFlight(_ screen: PaneScreen, _ count: UInt64, fedSequence: UInt64 = .max) -> PaneScreen {
    let facts = ViewFacts(
      columns: 120, rows: 40, ptyColumns: 120, ptyRows: 40, topVisibleRow: 0, bufferBase: 0,
      feed: ViewFeed.Snapshot(
        framesHanded: 10 + count, framesFed: 10, fedBytes: 1, secondsSinceFed: 0, secondsOldestInFlight: 0, fedSequence: fedSequence),
      focus: ViewFacts.Focus(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: false))
    return PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: screen.isCursorVisible,
      isAlternateScreen: screen.isAlternateScreen, view: facts)
  }

  // MARK: Nothing in the way

  /// ⟲ With no overlay anywhere, the write goes in whole: the pastes, the CR, the record. The last look costs one look.
  func testWithNoOverlayTheWriteGoesIn() async throws {
    let stage = try stage()
    let outcome = try await run(stage)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn)
    XCTAssertEqual(stage.look.lastLooks, 1)
  }

  // An ordinary fork can show the same main box and status row. The rollout finder can see it
  // between the guard's approval and the final Enter, even when the pane and PTY stay the same.
  func testChangedRolloutAtTheLastLookKeepsThePastesAndWithholdsEnter() async throws {
    try await checkRolloutAtEnter(.fork)
  }

  func testRolloutAwayAndBackAtTheLastLookKeepsThePastesAndWithholdsEnter() async throws {
    try await checkRolloutAtEnter(.forkAndBack)
  }

  func testObservingTheSameRolloutAtTheLastLookStillSubmitsOnce() async throws {
    try await checkRolloutAtEnter(.same)
  }

  private enum RolloutChange { case same, fork, forkAndBack }

  private func checkRolloutAtEnter(_ change: RolloutChange) async throws {
    let stage = try stage()
    let (monitor, original, main) = (stage.monitor, stage.cli.rolloutPath, stage.main)
    let fork = stage.folder.path("fork.jsonl")
    let history = try String(contentsOfFile: original, encoding: .utf8)
    try stage.folder.write("fork.jsonl", history.replacingOccurrences(of: #""r1""#, with: #""r2""#))
    stage.look.atLastLook = { _ in
      monitor.followCLIFile(change == .same ? original : fork)
      if change == .forkAndBack { monitor.followCLIFile(original) }
      monitor.waitForCodexThreadReads()
      return main
    }

    let write = try messageWrite()
    let outcome = try await run(stage, write)
    let injection = write.injection.startingBodyOnItsOwnLine()
    let pastes = [injection.lineWrite, try XCTUnwrap(injection.bodyWrite)]
    XCTAssertEqual(stage.look.lastLooks, 1)
    if change != .same {
      XCTAssertEqual(stage.cli.writes, pastes, "Only the approved pastes reached the PTY")
      guard case .uncertain(let reason, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
      XCTAssertEqual(WithholdCode.of(reason), .sessionChanged)
      XCTAssertTrue(monitor.current.signals.machine.isBreakerOpen)
    } else {
      XCTAssertEqual(stage.cli.writes, pastes + [Self.carriageReturn])
      guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    }
  }

  // MARK: The body starts on its own line (headed-1108g R3)

  /// ⟲ Codex stores two pastes with no break between them, so the body's start line ran on after the preface. The body's paste now starts with a line break, inside the paste: one prompt, one CR, and the line's bytes as they were. Mutant: the runner does not ask for the break.
  func testACodexBodyPasteStartsOnItsOwnLine() async throws {
    let stage = try stage()
    let write = try messageWrite()
    let outcome = try await run(stage, write)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let body = try XCTUnwrap(write.injection.body).text
    let expectedBody = PromptInjection.pasteStart + Data(("\n" + body).utf8) + PromptInjection.pasteEnd
    XCTAssertEqual(stage.cli.writes, [write.injection.lineWrite, expectedBody, Self.carriageReturn])
    XCTAssertEqual(stage.cli.writes.filter { $0 == Self.carriageReturn }.count, 1, "one prompt: no early Return")
  }

  /// Claude's bytes stay as they were: it shows the break by itself.
  func testAClaudeBodyPasteIsUnchanged() throws {
    let write = try messageWrite()
    let same = PaneInjectionRunner.bodyOnItsOwnLine(write, provider: .claude)
    XCTAssertEqual(same.injection.bodyWrite, write.injection.bodyWrite)
    XCTAssertEqual(same.injection.lineWrite, write.injection.lineWrite)
  }

  /// The delivered-record check still finds the line marker and the body nonce with the break between them.
  func testTheBreakKeepsTheRecordMarkers() throws {
    let injection = try messageWrite().injection.startingBodyOnItsOwnLine()
    let record = try LegacyWords.preface(id: "1a2b3c4d5e6f7a8b", sender: "claude·personal·opus 2").get().text
      + "\n" + (try XCTUnwrap(injection.body)).text
    XCTAssertEqual(PromptMarkers.markers(in: record), injection.recordMarkers)
    XCTAssertEqual(injection.recordMarkers.count, 2)
  }

  /// A body Codex draws as a placeholder keeps its bytes (and its placeholder count): the placeholder hides the seam.
  func testACollapsedBodyKeepsItsBytes() throws {
    let line = try LegacyWords.preface(id: "9f3a1c7e", sender: "corc·personal").get()
    let long = String(repeating: "The build passed on the second try. ", count: 40)
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(long).get(), nonce: "b1c2d3e4f5a60718").get()
    XCTAssertGreaterThan(body.text.unicodeScalars.count, PromptInjection.codexInlinePasteLimit)
    let injection = try PromptInjection.make(line: line, body: body).get()
    XCTAssertEqual(injection.startingBodyOnItsOwnLine().bodyWrite, injection.bodyWrite)
  }

  // MARK: A size change at the last look (CX8g)

  /// A screen's rows as a view reads them `seconds` after its size changed.
  private func afterSizeChange(_ screen: PaneScreen, _ seconds: TimeInterval) -> PaneScreen {
    let facts = ViewFacts(
      columns: 120, rows: 40, ptyColumns: 120, ptyRows: 40, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: ViewFacts.Focus(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: false), secondsSinceSizeChange: seconds)
    return PaneScreen(
      rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: screen.isCursorVisible,
      isAlternateScreen: screen.isAlternateScreen, view: facts)
  }

  /// ⟲ Mutant: the last look tries again on its short retries. The pane changes size right before the CR, and the look says nothing for a second: the CR waits it out and goes, and Corc's text never stays in the box.
  func testASizeChangeAtTheLastLookWaitsAndTheEnterGoes() async throws {
    let stage = try stage()
    let clock = stage.clock
    let main = stage.main
    let across = afterSizeChange(main, 0.1)
    let settlesAt = clock.now.addingTimeInterval(1.5)
    stage.look.atLastLook = { _ in clock.now < settlesAt ? across : main }
    let outcome = try await run(stage)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn)
    XCTAssertGreaterThan(stage.look.lastLooks, 1)
    XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen)
  }

  /// ⟲ A size that never settles: no Enter, in the word it always had, and bounded.
  func testASizeThatNeverSettlesGetsNoEnter() async throws {
    let stage = try stage()
    let across = afterSizeChange(stage.main, 0.1)
    stage.look.atLastLook = { _ in across }
    let outcome = try await run(stage)
    guard case .uncertain(let reason, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(reason, WithholdReason.codexScreenMoved)
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  // MARK: #87: a pane too narrow for Codex's status row

  /// The narrow-pane capture's screen. A row cut in the folder needs no thread name, and this stage has none.
  private func narrow(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: CodexNarrowPaneTests.path)
  }

  /// A stage at the narrow capture's empty box, whose look turns to `afterFirstByte` when the first paste goes in.
  private func narrowStage(afterFirstByte: PaneScreen) throws -> Stage {
    let stage = try stage()
    stage.look.everyOtherLook = try narrow("long-main-40")
    let look = stage.look
    stage.cli.afterWrite = { _ in look.everyOtherLook = afterFirstByte }
    return stage
  }

  /// The rotation's real request, of the capture's nonce.
  private func requestWrite() throws -> AutomationWrite {
    let nonce = "1a2b3c4d5e6f7a8b"
    guard case .success(let line) = PromptLine.replaying(LegacyWords.request(nonce: nonce), marker: nonce) else { throw XCTSkip("no line") }
    return AutomationWrite(kind: .handoffRequest, injection: PromptInjection(line: line))
  }

  private func capped(_ name: String) throws -> PaneScreen { try CodexScreenFixture.screen(name, in: "codex/cx8g-capped-box-screens.txt") }

  /// ⟲ Mutant: the runner keeps no record. A withheld Enter leaves the request in the box, and the record says so. A write that never typed leaves none.
  func testAWithheldEnterIsRecordedAsLeftInTheBox() async throws {
    let stage = try stage()
    stage.look.everyOtherLook = try capped("idle-58x19")
    let side = try capped("side-typed-58x19")
    let look = stage.look
    stage.cli.afterWrite = { _ in look.everyOtherLook = side }
    look.atLastLook = { _ in side }
    _ = try await run(stage, try requestWrite())
    _ = await stage.pane.drain()
    let holds = stage.monitor.current.signals.machine.injectionVerdict(
      for: .handoffRequest, now: stage.clock.now, context: VerdictContext(writeGate: .allowed, terminal: stage.monitor.current.signals.terminal, codexScreen: .mainConversation)).holds
    XCTAssertTrue(holds.contains(.ownWriteInBox(.handoffRequest)), "\(holds)")
  }

  /// ⟲ Mutant: the runner keeps the record on any uncertain write. The Enter went and no record of the prompt came: the text has left the box, so the words "is in this session's box" would be false, and they would stand until a settled look. The breaker opens, as ever.
  func testAnEnterSentWithNoRecordLeavesNothingInTheBox() async throws {
    let stage = try stage()
    stage.cli.isPromptRecorded = false
    let outcome = try await run(stage)
    guard case .uncertain(_, enterSent: true, _) = outcome else { return XCTFail("\(outcome)") }
    _ = await stage.pane.drain()
    let signals = stage.monitor.current.signals
    let holds = signals.machine.injectionVerdict(
      for: .message, now: stage.clock.now, context: VerdictContext(writeGate: .allowed, terminal: signals.terminal, codexScreen: .mainConversation)).holds
    XCTAssertFalse(holds.contains(.ownWriteInBox(.message)), "\(holds)")
    XCTAssertTrue(signals.machine.isBreakerOpen)
  }

  /// ⟲ CX8f finding 1, whole: the request goes into a short, narrow pane, whose box scrolled over its first word and whose row is cut. The Enter goes, and the request isn't left in the box.
  func testTheRequestGetsItsEnterInACappedBox() async throws {
    let stage = try stage()
    stage.look.everyOtherLook = try capped("idle-58x19")
    let typed = try capped("typed-58x19")
    let look = stage.look
    stage.cli.afterWrite = { _ in look.everyOtherLook = typed }
    look.atLastLook = { _ in typed }
    let outcome = try await run(stage, try requestWrite())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn)
    XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen)
  }

  /// A real message, in the capture's words, into a stage whose box shows `line` once the preface went in and `whole` once the body did.
  private func messageStage(line: String, whole: String) throws -> Stage {
    let boxes = { (name: String) in try CodexScreenFixture.screen(name, in: CodexCappedMessageTests.path) }
    let (lineFrame, wholeFrame) = (try boxes(line), try boxes(whole))
    let stage = try stage()
    stage.look.everyOtherLook = try capped("idle-58x19")
    let (look, cli) = (stage.look, stage.cli)
    cli.afterWrite = { _ in look.everyOtherLook = cli.writes.count == 1 ? lineFrame : wholeFrame }
    look.atLastLook = { _ in wholeFrame }
    return stage
  }

  private func cappedMessage(_ body: String) throws -> AutomationWrite {
    let line = try LegacyWords.preface(id: "9f3a1c7e", sender: "corc·personal").get()
    let framed = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(body).get(), nonce: "b1c2d3e4f5a60718").get()
    return AutomationWrite(kind: .message, injection: try PromptInjection.make(line: line, body: framed).get())
  }

  /// ⟲ The review's HIGH, whole: a one-line message, two paragraphs, a collapsed body and a last row that fills the width, each into a short, narrow pane. The Enter goes, and nothing stays in the box. Mutant: the pane keeps a collapsed body's text.
  func testAMessageGetsItsEnterInACappedBox() async throws {
    let moved = Array(repeating: "The build passed on the second try after the fixture moved.", count: 20).joined(separator: " ")
    let cases = [
      ("PONG please.", "line-58x19", "short-58x19"),
      ("PONG please.", "line-39x13", "short-39x13"),
      ("Step 2 is done. The count is 1582.\n\nThe next step is step 3. Say so when you start it.", "line-58x19", "para-58x19"),
      (moved, "line-58x13", "collapsed-58x13"),
      (moved, "line-30x13", "collapsed-30x13"),
    ]
    for (body, line, whole) in cases {
      let stage = try messageStage(line: line, whole: whole)
      let outcome = try await run(stage, try cappedMessage(body))
      guard case .recorded = outcome else { return XCTFail("\(whole): \(outcome)") }
      XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn, whole)
      XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen, whole)
    }
  }

  /// Both copies of the capture's nonce broke, as the live bytes did (`adc31cc3e`, gap, `13bb22`).
  private static let holedNonce: @Sendable (String) -> String = { $0.replacingOccurrences(of: "b1c2d3e4f5a60718", with: "b1c2d\u{1B}[5;3He4f5a60718") }

  /// ⟲ CX8j, whole, live 1 of 5: the body shows on the screen, its nonce's bytes have holes. The Enter goes, nothing stays in the box, and no breaker opens: overnight, the next write can go in. Mutant: the runner's pending look or the guard asks the bytes alone.
  func testAMessageWhoseNonceHasHolesGetsItsEnter() async throws {
    let cases = [
      ("PONG please.", "line-58x19", "short-58x19"),
      ("PONG please.", "line-39x13", "short-39x13"),
      ("Step 2 is done. The count is 1582.\n\nThe next step is step 3. Say so when you start it.", "line-58x19", "para-58x19"),
    ]
    for (body, line, whole) in cases {
      let stage = try messageStage(line: line, whole: whole)
      stage.cli.drawsPaste = Self.holedNonce
      let outcome = try await run(stage, try cappedMessage(body))
      guard case .recorded = outcome else { return XCTFail("\(whole): \(outcome)") }
      XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn, whole)
      XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen, whole)
    }
  }

  /// ⟲ The same holes, the box a `/side` conversation's by the time the Enter is due: no Enter. Nothing Corc types lands in the wrong conversation.
  func testAHoledMessageInASideBoxGetsNoEnter() async throws {
    let stage = try messageStage(line: "line-58x19", whole: "side-short-58x19")
    stage.cli.drawsPaste = Self.holedNonce
    let outcome = try await run(stage, try cappedMessage("PONG please."))
    guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ The same pastes, the box a `/side` conversation's by the time the Enter is due: no Enter, whichever the body.
  func testAMessageInASideBoxGetsNoEnter() async throws {
    let cases = [("PONG please.", "side-short-58x19"), (Array(repeating: "The build passed on the second try after the fixture moved.", count: 20).joined(separator: " "), "side-collapsed-58x13")]
    for (body, whole) in cases {
      let stage = try messageStage(line: "line-58x19", whole: whole)
      let outcome = try await run(stage, try cappedMessage(body))
      guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(whole): \(outcome)") }
      XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn), whole)
    }
  }

  /// ⟲ Mutant: a capped box stands on rows alone. The conversation changes under the write, to a `/side` box holding the same text: no Enter, and the words say why.
  func testASideBoxWithTheSameTextGetsNoEnter() async throws {
    let stage = try stage()
    stage.look.everyOtherLook = try capped("idle-58x19")
    let side = try capped("side-typed-58x19")
    let look = stage.look
    stage.cli.afterWrite = { _ in look.everyOtherLook = side }
    look.atLastLook = { _ in side }
    let outcome = try await run(stage, try requestWrite())
    guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ A key after the paste stops the Enter, in a capped box as in any other.
  func testAKeyAfterThePasteStopsACappedBoxsEnter() async throws {
    let stage = try stage()
    stage.look.everyOtherLook = try capped("idle-58x19")
    let typed = try capped("typed-58x19")
    let look = stage.look
    let monitor = stage.monitor
    stage.cli.afterWrite = { _ in
      look.everyOtherLook = typed
      monitor.recordUserInput(isSubmitKey: false, isTextEdit: true)
    }
    let outcome = try await run(stage, try requestWrite())
    guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ #87, the owner's symptom: a message goes all the way into a pane too narrow for the row. The first look stands on main's empty box; every later one, the box
  /// holding the write and the Enter's last look too, stands on that one.
  func testAWriteGoesAllTheWayInAPaneTooNarrowForTheRow() async throws {
    let stage = try narrowStage(afterFirstByte: try narrow("long-typed-40"))
    let outcome = try await run(stage, try messageWrite(legacy: true))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn)
  }

  /// ⟲ #87: a `/side` conversation shows at a narrow width after the first byte went in. No Enter, whichever the box holds: the write stays where it was typed.
  func testASideConversationAfterTheFirstByteStopsTheEnter() async throws {
    for name in ["side-40", "side-draft-40"] {
      let stage = try narrowStage(afterFirstByte: try narrow(name))
      let outcome = try await run(stage)
      guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(name): \(outcome)") }
      XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn), name)
    }
  }

  /// ⟲ #87, review F1: past the first byte the screen shows another box, with no key, and its side hint is off the row (a later Codex could draw this). Its text isn't this write's: no CR.
  func testABoxThatDoesntStartWithThisWriteStopsTheEnter() async throws {
    let draft = try narrow("side-draft-40")
    let stage = try narrowStage(afterFirstByte: draft.replacing([draft.rows.count - 1: "  tab to queue message"]))
    let outcome = try await run(stage)
    guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ #87, review F2: a pane's first look stands on nothing of a write's: a box holding text at a narrow width, even text like this write's, gets no byte at all.
  func testABoxHoldingTextAtTheFirstLookWritesNothing() async throws {
    let stage = try narrowStage(afterFirstByte: try narrow("long-typed-40"))
    stage.look.everyOtherLook = try narrow("long-typed-40")
    let outcome = try await run(stage)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(stage.cli.writes.isEmpty)
  }

  /// ⟲ #87: a `/side` conversation at a narrow width before the first byte: no byte at all.
  func testASideConversationAtANarrowWidthTypesNothing() async throws {
    let stage = try narrowStage(afterFirstByte: try narrow("side-40"))
    stage.look.everyOtherLook = try narrow("side-40")
    let outcome = try await run(stage)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(stage.cli.writes.isEmpty)
  }

  // MARK: The overlay comes after the verdict, before the byte

  /// ⟲ A6: the verdict passed; the overlay shows at the last look. No CR, nothing approved: the write ends uncertain in the overlay's
  /// words, the breaker opens, and the pastes stay in the box for the owner. For each kind.
  func testAnOverlayAtTheLastLookStopsTheEnter() async throws {
    for (name, kind) in [("x-exec-120", CodexApprovalKind.exec), ("x-patch-120", .patch), ("m-sub-mcp", .mcpTool), ("f-text-120", .form), ("u-sub-exec", .exec)] {
      let stage = try stage()
      let overlay = try screen(name)
      stage.look.atLastLook = { _ in overlay }
      let outcome = try await run(stage)
      XCTAssertEqual(outcome, .uncertain(kind.hold.text, enterSent: false), name)
      XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn), name)
      XCTAssertEqual(stage.look.lastLooks, 1, "\(name): an overlay won't pass: no second try")
      XCTAssertTrue(stage.monitor.current.signals.machine.isBreakerOpen, name)
    }
  }

  /// ⟲ A6: the overlay's bytes reach the PTY after the mark, and the view hasn't drawn them: the look still shows the main input box. The
  /// output gate stops the byte, and the next try's verdict reads the overlay.
  func testAFrameAfterTheMarkStopsTheEnter() async throws {
    let stage = try stage()
    let overlay = try screen("x-exec-120")
    let (cli, main) = (stage.cli, stage.main)
    stage.look.atLastLook = { index in
      guard index == 1 else { return overlay }
      cli.print("\u{1B}[?2026h overlay bytes")
      stage.look.everyOtherLook = overlay
      return main
    }
    let outcome = try await run(stage)
    XCTAssertEqual(outcome, .uncertain(CodexApprovalKind.exec.hold.text, enterSent: false))
    XCTAssertFalse(cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ A harmless frame in the gap (a title's tick): the look goes out of date, and the CR waits for a fresh decision, then goes.
  func testAHarmlessFrameInTheGapOnlyDelaysTheEnter() async throws {
    let stage = try stage()
    let (cli, main) = (stage.cli, stage.main)
    stage.look.atLastLook = { index in
      if index == 1 { cli.print("\u{1B}]0;title\u{07}") }
      return main
    }
    let outcome = try await run(stage)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(cli.writes.last, Self.carriageReturn)
    XCTAssertEqual(stage.look.lastLooks, 2)
  }

  /// ⟲ Frames that keep coming at each last look: bounded tries, then the write ends uncertain with no CR.
  func testFramesThatKeepComingEndTheWriteWithNoEnter() async throws {
    let stage = try stage()
    let (cli, main) = (stage.cli, stage.main)
    let overlay = try screen("x-exec-120")
    stage.look.atLastLook = { index in
      // Past any budget, a named failure, not a test that spins: the outcome's words change.
      guard index < 50 else { return overlay }
      cli.print("x")
      return main
    }
    let outcome = try await run(stage)
    XCTAssertEqual(outcome, .uncertain(WithholdReason.codexScreenMoved, enterSent: false))
    XCTAssertFalse(cli.writes.contains(Self.carriageReturn))
    XCTAssertEqual(stage.look.lastLooks, PaneInjectionRunner.codexEnterRetries + 1)
  }

  /// ⟲ Frames on their way to the view at the last look: its rows are older than what Codex shows. No CR on that look.
  func testFramesInFlightAtTheLastLookStopTheEnter() async throws {
    let stage = try stage()
    let late = withFramesInFlight(stage.main, 1)
    let main = stage.main
    stage.look.atLastLook = { index in index == 1 ? late : main }
    let outcome = try await run(stage)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.look.lastLooks, 2, "one look with a frame in flight, one with none")
  }

  /// ⟲ A last look that can't read the main conversation — no view, a half-drawn frame, a sub-agent's view — is no proof either.
  func testALastLookThatCannotReadTheInputBoxStopsTheEnter() async throws {
    let unread = PaneScreen(rows: ["x", "y", "z"], cursorRow: 0, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true)
    let halfDrawn = try screen("m-box-pasted")
    let redrawing = PaneScreen(
      rows: halfDrawn.rows, cursorRow: halfDrawn.cursorRow, cursorColumn: halfDrawn.cursorColumn, isCursorVisible: true,
      isAlternateScreen: true, isRedrawing: true)
    for bad in [nil, unread, redrawing] as [PaneScreen?] {
      let stage = try stage()
      let overlay = try screen("x-exec-120")
      // Past any budget, a named failure, not a test that spins.
      stage.look.atLastLook = { index in index < 50 ? bad : overlay }
      let outcome = try await run(stage)
      XCTAssertEqual(outcome, .uncertain(WithholdReason.codexScreenMoved, enterSent: false))
      XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
    }
  }

  /// ⟲ The owner's key in the gap still stops the byte, with the owner's words.
  func testAKeyInTheGapStillStopsTheEnter() async throws {
    let stage = try stage()
    let (monitor, main) = (stage.monitor, stage.main)
    stage.look.atLastLook = { _ in
      monitor.recordUserInput(isSubmitKey: false)
      return main
    }
    let outcome = try await run(stage)
    XCTAssertEqual(outcome, .uncertain(PaneInjectionRunner.typedBeforeTheEnter, enterSent: false))
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  // MARK: The verdict itself

  /// ⟲ The overlay shows at the verdict right before the CR: the guard withholds it, and no last look is needed. (It shows from the paste
  /// on here: a form takes the paste, and its echo would read as the box's.)
  func testAnOverlayAtTheVerdictWithholdsTheEnter() async throws {
    let stage = try stage()
    let overlay = try screen("f-text-120")
    let cli = stage.cli
    let look = stage.look
    cli.afterWrite = { [weak look] _ in look?.everyOtherLook = overlay }
    let outcome = try await run(stage, try lineWrite(kind: .message))
    XCTAssertEqual(outcome, .uncertain(CodexApprovalKind.form.hold.text, enterSent: false))
    XCTAssertFalse(cli.writes.contains(Self.carriageReturn))
    XCTAssertEqual(look.lastLooks, 0)
  }

  // MARK: The window after the last paste

  private func secondsFromThePaste(_ stage: Stage) throws -> TimeInterval {
    try XCTUnwrap(stage.cli.enterAt, "no CR").timeIntervalSince(try XCTUnwrap(stage.cli.pasteBeganAt))
  }

  /// ⟲ M4: an echo that comes past the window costs a moment, not the message: the CR waits for the settle, on a new look, and goes.
  func testAnEchoPastTheWindowWaitsForTheSettle() async throws {
    let stage = try stage(echoDelay: PaneInjectionRunner.codexEnterWindow + 0.1)
    let outcome = try await run(stage, try lineWrite(kind: .message))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertGreaterThanOrEqual(try secondsFromThePaste(stage), PaneInjectionRunner.codexEnterSettle)
    XCTAssertEqual(stage.look.lastLooks, 2, "the look before the settle says nothing")
    XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen)
  }

  /// ⟲ M4: the echo keeps its old budget: 2.5 s goes in, on its own look, with no wait.
  func testASlowEchoStillGoesIn() async throws {
    let stage = try stage(echoDelay: 2.5)
    let outcome = try await run(stage, try lineWrite(kind: .message))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertGreaterThanOrEqual(try secondsFromThePaste(stage), 2.5)
    XCTAssertEqual(stage.look.lastLooks, 1)
  }

  /// ⟲ M4: what the settle is for: an approval Codex held back comes up, and the new look reads it. No CR: the write holds, as at any overlay.
  func testAnOverlayDrawnByTheSettleHolds() async throws {
    let stage = try stage(echoDelay: PaneInjectionRunner.codexEnterWindow + 0.1)
    let (main, overlay) = (stage.main, try screen("u-sub-exec"))
    stage.look.atLastLook = { index in index == 1 ? main : overlay }
    let outcome = try await run(stage, try lineWrite(kind: .message))
    XCTAssertEqual(outcome, .uncertain(CodexApprovalKind.exec.hold.text, enterSent: false))
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ M1: a 5 s stall at the last look. The look can't speak for the byte: it began before the settle. A new look does, and the CR goes on
  /// that one.
  func testAStallAtTheLastLookGetsANewLook() async throws {
    let stage = try stage()
    let (clock, main) = (stage.clock, stage.main)
    stage.look.atLastLook = { index in
      if index == 1 { clock.advance(5) }
      return main
    }
    let outcome = try await run(stage)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.look.lastLooks, 2)
    // The same stall with the overlay up by the new look: no CR.
    let second = try self.stage()
    let (clock2, main2, overlay) = (second.clock, second.main, try screen("x-exec-120"))
    second.look.atLastLook = { index in
      guard index == 1 else { return overlay }
      clock2.advance(5)
      return main2
    }
    let stalled = try await run(second)
    XCTAssertEqual(stalled, .uncertain(CodexApprovalKind.exec.hold.text, enterSent: false))
    XCTAssertFalse(second.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ M1: a stall right after the paste, in the drain's own hop. The window counts from the paste's start, not from any stamp after a
  /// hop, and the check is the byte's: whatever the stall, the CR goes inside the window or after the settle. Never between: an approval
  /// Codex held back may come up there.
  func testNoEnterGoesBetweenTheWindowAndTheSettle() async throws {
    for stall in [0, 0.1, 0.2, 0.3, 0.35, 0.45, 0.5, 0.6, 0.7, 0.75, 0.85, 1.0, 1.5, 5.0] {
      let stage = try stage()
      let (clock, look, cli) = (stage.clock, stage.look, stage.cli)
      look.atOtherLook = {
        guard cli.pasteBeganAt != nil, look.atOtherLook != nil else { return }
        look.atOtherLook = nil
        clock.advance(stall)
      }
      let outcome = try await run(stage, try lineWrite(kind: .message))
      guard case .recorded = outcome else {
        XCTFail("stall \(stall): \(outcome)")
        continue
      }
      let seconds = try secondsFromThePaste(stage)
      XCTAssertTrue(
        seconds <= PaneInjectionRunner.codexEnterWindow || seconds >= PaneInjectionRunner.codexEnterSettle,
        "stall \(stall): the CR went \(seconds) s after the paste")
    }
  }

  /// ⟲ M1: a paste slow to go in: the window counts from when it began, and the settle from when it was all in. Codex's own 1 s can only have
  /// started once it read the paste's end.
  func testASlowPasteCountsFromItsStartAndSettlesFromItsEnd() async throws {
    let stage = try stage()
    stage.cli.pasteTakes = 0.5
    let outcome = try await run(stage, try lineWrite(kind: .message))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let enter = try XCTUnwrap(stage.cli.enterAt)
    XCTAssertGreaterThanOrEqual(enter.timeIntervalSince(try XCTUnwrap(stage.cli.pasteEndedAt)), PaneInjectionRunner.codexEnterSettle)
  }

  /// ⟲ L3: a look that holds no frame up to the mark: a frame is in the scrollback a moment before it is counted as handed, so none in flight
  /// says nothing. The view's own number for the frame does. No CR on that look.
  func testALookBehindTheMarkStopsTheEnter() async throws {
    let stage = try stage()
    let behind = withFramesInFlight(stage.main, 0, fedSequence: 0)
    let main = stage.main
    stage.look.atLastLook = { index in index == 1 ? behind : main }
    let outcome = try await run(stage, try lineWrite(kind: .message))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.look.lastLooks, 2)
  }

  /// ⟲ Inside the window a slow echo is only slow: the CR goes.
  func testAnEnterInsideTheWindowGoesIn() async throws {
    let stage = try stage(echoDelay: PaneInjectionRunner.codexEnterWindow - 0.2)
    let outcome = try await run(stage, try lineWrite(kind: .message))
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn)
  }

  /// ⟲ The window stays inside what it leans on: Codex's 1 s, with room for the CR's trip; and it holds Corc's own delay before the CR.
  func testTheWindowFitsBetweenTheDelayAndCodexsRule() {
    XCTAssertLessThan(PaneInjectionRunner.codexEnterWindow, 1)
    XCTAssertGreaterThan(PaneInjectionRunner.codexEnterSettle, 1.1, "room for the frame of an approval Codex held back")
    XCTAssertGreaterThan(PaneInjectionRunner.codexEnterWindow, PromptInjection.enterDelay + PaneInjectionRunner.pollInterval * 4)
  }

  // MARK: The screen watch and the tap, through the monitor

  private func signals(in events: [PaneSignalEvent]) -> [AgentSignal.Kind] {
    events.compactMap { event in
      if case .signal(let signal) = event { return signal.kind }
      return nil
    }
  }

  /// ⟲ The watch's look reaches the fold at once and the services with the next poll: Waiting, the owner asked, then at the prompt again.
  func testTheWatchsLookReachesTheFoldAndTheNextPoll() throws {
    let stage = try stage()
    _ = stage.monitor.poll()
    let overlay = try screen("u-sub-exec")
    stage.monitor.noteCodexLook(CodexOverlayLook(on: overlay))
    XCTAssertEqual(stage.monitor.current.signals.machine.state, .awaitingPermission)
    let shown = stage.monitor.poll().events
    XCTAssertEqual(signals(in: shown), [.screenDialogShown(isPermission: true)])
    XCTAssertTrue(shown.contains(where: \.asksOwner))
    // The same overlay at the next tick says nothing new; nor does a tick with no view.
    stage.monitor.noteCodexLook(CodexOverlayLook(on: overlay))
    stage.monitor.noteCodexLook(CodexOverlayLook(on: nil))
    XCTAssertEqual(signals(in: stage.monitor.poll().events), [])
    XCTAssertEqual(stage.monitor.current.signals.machine.state, .awaitingPermission)
    stage.monitor.noteCodexLook(CodexOverlayLook(on: stage.main))
    XCTAssertEqual(signals(in: stage.monitor.poll().events), [.screenDialogGone])
    guard case .atPrompt = stage.monitor.current.signals.machine.state else {
      return XCTFail("\(stage.monitor.current.signals.machine.state)")
    }
  }

  /// ⟲ The tap's look counts for the key it came with, and is a look like any other: an overlay the watch hasn't seen yet shows now, and
  /// the key is the overlay's. With none, a key is the prompt's. The monitor stamps both.
  func testTheTapsLookCountsForItsKey() throws {
    let stage = try stage()
    _ = stage.monitor.poll()
    let overlay = try screen("x-exec-120")
    let found = stage.monitor.recordUserInput(isSubmitKey: true, codexLook: CodexOverlayLook(on: overlay))
    XCTAssertEqual(signals(in: found), [.screenDialogShown(isPermission: true)])
    var machine = stage.monitor.current.signals.machine
    XCTAssertEqual(machine.state, .awaitingPermission)
    XCTAssertNil(machine.lastPromptInputAt)
    XCTAssertFalse(machine.hasUnsentDraft)
    stage.clock.advance(1.1)
    stage.monitor.noteCodexLook(CodexOverlayLook(on: stage.main))
    stage.monitor.recordUserInput(isSubmitKey: false, codexLook: CodexOverlayLook(on: stage.main))
    machine = stage.monitor.current.signals.machine
    XCTAssertTrue(machine.hasUnsentDraft)
    XCTAssertEqual(machine.lastPromptInputAt, stage.clock.now)
    // A key the monitors kept before the monitor existed, and any key with no look, is the prompt's.
    stage.monitor.recordUserInput(isSubmitKey: false)
    XCTAssertEqual(stage.monitor.current.signals.machine.lastPromptInputAt, stage.clock.now)
  }

  /// ⟲ D7: a Claude pane's monitor takes a look and does nothing with it.
  func testAClaudePanesMonitorIgnoresALook() throws {
    let stage = try stage(provider: .claude)
    _ = stage.monitor.poll()
    let before = stage.monitor.current.signals.machine.state
    stage.monitor.noteCodexLook(CodexOverlayLook(on: try screen("x-exec-120")))
    XCTAssertEqual(stage.monitor.poll().events, [])
    XCTAssertEqual(stage.monitor.current.signals.machine.state, before)
  }

  // MARK: D7: a Claude pane

  /// ⟲ A Claude pane's CR takes no last look and no gate: a frame in the gap changes nothing.
  func testAClaudePanesEnterTakesNoLookAndNoGate() throws {
    let stage = try stage(provider: .claude)
    let support = SignalSupport()
    let pane = MonitorInjectionPane(
      monitor: stage.monitor, writer: stage.cli, support: { support }, arbiter: { .granted },
      screen: { XCTFail("no look"); return nil })
    let done = expectation(description: "the CR")
    Task {
      let wrote = try await pane.writeEnter(Self.carriageReturn, decidedAt: stage.clock.now.addingTimeInterval(1))
      XCTAssertTrue(wrote)
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    XCTAssertEqual(stage.cli.writes, [Self.carriageReturn])
  }

  // MARK: CX5: the limit's own "continue", through the whole path

  /// A limit's screen, as its rows read in a pane that knows no thread name.
  private func limitScreen(_ name: String) throws -> PaneScreen {
    let shown = try CodexScreenFixture.screen(name, in: CodexLimitShapesTests.path)
    var rows = shown.rows
    rows[rows.count - 2] = "  GPT-6-Luna low · /private/tmp/corc-cx/cx5/repo"
    return PaneScreen(
      rows: rows, cursorRow: shown.cursorRow, cursorColumn: shown.cursorColumn, isCursorVisible: shown.isCursorVisible, isAlternateScreen: true)
  }

  /// A Codex pane whose second turn failed on the limit: the token count names the reset, 5 min on; the screen shows the captured limit.
  /// The clock stands at `offset` seconds past the due time: the reset plus 60 s.
  private func limitedStage(pastDue offset: TimeInterval = 1, clearance: Bool = true, limitSwitch: Switch = Switch(true)) async throws -> (Stage, LimitContinueClearance) {
    let dueClock = TestClock()
    let reset = dueClock.now.addingTimeInterval(300)
    let due = LimitContinueClearance(due: reset.addingTimeInterval(60), resume: .continueLine)
    let stage = try stage(limitContinue: clearance ? due : nil, limitSwitch: limitSwitch)
    try stage.cli.record("event_msg", ["type": "task_started", "turn_id": "t2", "root_turn_id": "t2", "model_context_window": 258_400])
    try stage.cli.record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "go on"]]])
    let resets = reset.timeIntervalSince1970
    try stage.cli.record(
      "event_msg",
      ["type": "token_count", "info": NSNull(), "rate_limits": ["limit_id": "codex", "primary": ["used_percent": 100.0, "window_minutes": 10_080, "resets_at": resets]]])
    try stage.cli.record(
      "event_msg",
      [
        "type": "task_complete", "turn_id": "t2", "last_agent_message": NSNull(),
        "error": ["message": "You’ve hit your usage limit.", "codex_error_info": "usage_limit_exceeded"],
      ])
    stage.look.everyOtherLook = try limitScreen("c-continue-due")
    let pasted = try limitScreen("c-continue-pasted")
    stage.cli.afterWrite = { [look = stage.look] _ in look.everyOtherLook = pasted }
    stage.clock.advance(due.due.timeIntervalSince(stage.clock.now) + offset)
    _ = await stage.pane.drain()
    return (stage, due)
  }

  private func continueWrite(kind: WriteKind = .limitContinue, _ clearance: LimitContinueClearance?) throws -> AutomationWrite {
    let nonce = "0123456789abcdef"
    guard case .success(let line) = PromptLine.replaying("CommandOS resume \(nonce): your usage limit has reset. Continue.", marker: nonce) else {
      throw XCTSkip("no line")
    }
    return AutomationWrite(kind: kind, injection: PromptInjection(line: line), limitContinue: clearance)
  }

  /// ⟲ D2: with the switch on, once due, on the captured limit screen: the line, the CR, the agent's record. One new turn.
  func testTheLimitContinueGoesInWholeOnceDue() async throws {
    let (stage, due) = try await limitedStage()
    let write = try continueWrite(due)
    let outcome = try await run(stage, write)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [write.injection.lineWrite, Self.carriageReturn])
    XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen)
  }

  /// ⟲ A second short of due: not a byte.
  func testTheLimitContinueBeforeItsDueTimeWritesNothing() async throws {
    let (stage, due) = try await limitedStage(pastDue: -1)
    let outcome = try await run(stage, try continueWrite(due))
    guard case .notWritten(let why) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertTrue(why.hasPrefix("Usage limit:"), why)
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ A3, through the path: rotation's Continue on the same pane, past the same reset, writes nothing, even handed the clearance.
  func testRotationsContinueWritesNothingIntoTheLimit() async throws {
    let (stage, due) = try await limitedStage()
    let outcome = try await run(stage, try continueWrite(kind: .continuePrompt, due))
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ D1: the switch off from the start: not a byte, whatever the write carries.
  func testTheSwitchOffWritesNothing() async throws {
    let (stage, due) = try await limitedStage(limitSwitch: Switch(false))
    let outcome = try await run(stage, try continueWrite(due))
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ The switch goes off after the paste: no CR. It is read at every drain.
  func testTheSwitchGoingOffAfterThePasteStopsTheEnter() async throws {
    let limitSwitch = Switch(true)
    let (stage, due) = try await limitedStage(limitSwitch: limitSwitch)
    let pasted = try limitScreen("c-continue-pasted")
    stage.cli.afterWrite = { [look = stage.look] _ in
      look.everyOtherLook = pasted
      limitSwitch.isOn = false
    }
    let outcome = try await run(stage, try continueWrite(due))
    guard case .uncertain(_, let enterSent, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(enterSent)
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ A13, mutant: an overlay at the first look: not a byte. And at the last look, after the verdict: no CR.
  func testAnOverlayStopsTheLimitContinue() async throws {
    let (first, due) = try await limitedStage()
    first.look.everyOtherLook = try CodexScreenFixture.screen("o-overlay-exec", in: CodexLimitShapesTests.path)
    let held = try await run(first, try continueWrite(due))
    guard case .notWritten(let why) = held else { return XCTFail("\(held)") }
    XCTAssertEqual(first.cli.writes, [], why)

    let (last, again) = try await limitedStage()
    let overlay = try CodexScreenFixture.screen("o-overlay-exec", in: CodexLimitShapesTests.path)
    last.look.atLastLook = { _ in overlay }
    let outcome = try await run(last, try continueWrite(again))
    XCTAssertEqual(outcome, .uncertain(CodexApprovalKind.exec.hold.text, enterSent: false))
    XCTAssertFalse(last.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ D4: a screen that isn't a captured limit: not a byte. Here a goal the owner paused, for either write.
  func testAnUncapturedScreenWritesNothing() async throws {
    let (stage, due) = try await limitedStage()
    stage.look.everyOtherLook = try CodexScreenFixture.screen("gp-goal-paused", in: CodexLimitShapesTests.path)
    let outcome = try await run(stage, try continueWrite(due))
    XCTAssertEqual(outcome, .notWritten(InjectionHold.limitGoalPausedByOwner.text))
    XCTAssertEqual(stage.cli.writes, [])
    let (paused, again) = try await limitedStage()
    paused.look.everyOtherLook = try CodexScreenFixture.screen("gp-goal-paused", in: CodexLimitShapesTests.path)
    let goal = try goalWrite(again.due)
    let held = try await run(paused, goal)
    XCTAssertEqual(held, .notWritten(InjectionHold.limitGoalPausedByOwner.text))
    XCTAssertEqual(paused.cli.writes, [])
  }

  // MARK: A goal at its limit (Chase, 2026-11-02: "Yes, resume it")

  private func goalScreen(_ name: String = "gr-goal-due", in path: String = CodexLimitShapesTests.path) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: path)
  }

  private func goalWrite(_ due: Date) throws -> AutomationWrite {
    try XCTUnwrap(AutomationWrite.limitContinue(LimitContinueClearance(due: due, resume: .goalResume), nonce: "0123456789abcdef"))
  }

  /// `limitedStage` with a goal's screen and its clearance: the box takes the paste as the capture drew it.
  private func goalStage(
    resume: LimitResume = .goalResume, due dueScreen: String = "gr-goal-due", pasted: String = "gr-goal-pasted", in path: String = CodexLimitShapesTests.path
  ) async throws -> (Stage, AutomationWrite) {
    let dueClock = TestClock()
    let reset = dueClock.now.addingTimeInterval(300)
    let due = reset.addingTimeInterval(60)
    let clearance = LimitContinueClearance(due: due, resume: resume)
    // The narrow captures' own folder: a row cut in it stands on the folder the rollout names (round D).
    let stage = try stage(limitContinue: clearance, limitSwitch: Switch(true), cwd: path == CodexNarrowGoalTests.path ? CodexNarrowGoalTests.folder : "/private/tmp/x")
    try stage.cli.record("event_msg", ["type": "task_started", "turn_id": "t2", "root_turn_id": "t2", "model_context_window": 258_400])
    try stage.cli.record(
      "event_msg",
      ["type": "token_count", "info": NSNull(), "rate_limits": ["limit_id": "codex", "primary": ["used_percent": 100.0, "window_minutes": 10_080, "resets_at": reset.timeIntervalSince1970]]])
    try stage.cli.record(
      "event_msg",
      ["type": "task_complete", "turn_id": "t2", "last_agent_message": NSNull(), "error": ["message": "You’ve hit your usage limit.", "codex_error_info": "usage_limit_exceeded"]])
    stage.look.everyOtherLook = try goalScreen(dueScreen, in: path)
    let afterPaste = try goalScreen(pasted, in: path)
    stage.cli.afterWrite = { [look = stage.look] _ in look.everyOtherLook = afterPaste }
    stage.clock.advance(due.timeIntervalSince(stage.clock.now) + 1)
    _ = await stage.pane.drain()
    return (stage, try XCTUnwrap(AutomationWrite.limitContinue(clearance, nonce: "0123456789abcdef")))
  }

  // MARK: Round E (MED-D): only a goal's resume reads the name at its drain

  /// ⟲ An ordinary message and the rotation's request into a TITLED Codex pane whose session index reads slowly (a stuck disk): their drains read no name and wait
  /// on none, so the name stays, every look reads main on it, and the write goes in whole, as at aa455c68. Mutant: every drain reads the name (the flag ignored).
  func testAnOrdinaryWriteReadsNoNameAtItsDrain() async throws {
    for write in [try messageWrite(), try requestWrite()] {
      let slow = SlowRead()
      let stage = try stage(titled: CodexNarrowGoalTests.title, slowIndex: slow)
      XCTAssertEqual(stage.monitor.current.signals.codexThread.threadName, CodexNarrowGoalTests.title, "\(write.kind)")
      slow.isOn = true
      let started = Date()
      let outcome = try await run(stage, write)
      guard case .recorded = outcome else { return XCTFail("\(write.kind): \(outcome)") }
      XCTAssertEqual(stage.cli.writes.last, Self.carriageReturn, "\(write.kind)")
      XCTAssertLessThan(Date().timeIntervalSince(started), 1.0, "\(write.kind): no drain waited on the index")
      XCTAssertEqual(stage.monitor.current.signals.codexThread.threadName, CodexNarrowGoalTests.title, "\(write.kind): the name kept")
      slow.isOn = false
      stage.monitor.waitForCodexThreadReads()
    }
  }

  // MARK: #86: a goal at its limit in a narrow pane

  /// ⟲ #86, Codex 0.166.0's own frames: the row is cut and ends in the goal's note at 65 and 80 columns. The whole write goes in: exactly `/goal resume` as a
  /// bracketed paste, the CR, Codex's own record. The look after the first byte stands on its first word, and the last look's box holds exactly the command.
  func testAGoalResumeGoesInWholeInANarrowPane() async throws {
    for width in [65, 80] {
      let (stage, write) = try await goalStage(due: "t-goal-\(width)", pasted: "t-pasted-\(width)", in: CodexNarrowGoalTests.path)
      let outcome = try await run(stage, write)
      guard case .recorded = outcome else { return XCTFail("\(width): \(outcome)") }
      XCTAssertEqual(stage.cli.writes, [PromptInjection.pasteStart + Data("/goal resume".utf8) + PromptInjection.pasteEnd, Self.carriageReturn], "\(width)")
    }
  }

  /// ⟲ #86: below the band (the row cut in the model's label, 62 columns), not a byte: the pane can't be read as the main conversation.
  func testAGoalResumeBelowTheBandWritesNothing() async throws {
    let (stage, write) = try await goalStage(due: "t-goal-62", pasted: "t-pasted-65", in: CodexNarrowGoalTests.path)
    let outcome = try await run(stage, write)
    guard case .notWritten = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ #86: a `/side` conversation shows after the first byte, at 65 columns: no Enter. The command stays in the box it went into.
  func testASideConversationAfterTheFirstByteStopsANarrowGoalResume() async throws {
    let (stage, write) = try await goalStage(due: "t-goal-65", pasted: "s-side-open-65", in: CodexNarrowGoalTests.path)
    let outcome = try await run(stage, write)
    guard case .uncertain(_, enterSent: false, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ #86: in a narrow pane the last look reads as main on the write's first word alone, so the box's exact command is the guarded Enter's to prove:
  /// `/goal resume x` at the last look gets no CR.
  func testTheLastLookHoldsANarrowGoalResumesEnter() async throws {
    let (stage, write) = try await goalStage(due: "t-goal-65", pasted: "t-pasted-65", in: CodexNarrowGoalTests.path)
    let other = withBox("› /goal resume x", on: try goalScreen("t-pasted-65", in: CodexNarrowGoalTests.path))
    XCTAssertEqual(
      CodexScreenReader.read(other, hasHadSubAgent: false, threadName: nil, ownWriteStart: "/goal", folder: CodexNarrowGoalTests.folder), .mainConversation, "main on the first word")
    stage.look.atLastLook = { _ in other }
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .uncertain(WithholdReason.goalResumeNotInTheBox, enterSent: false))
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ The whole write on the goal's captured screens: exactly `/goal resume` as a bracketed paste, the CR, Codex's own `user.goal` record. No other byte.
  func testAGoalResumeGoesInWhole() async throws {
    let (stage, write) = try await goalStage()
    let outcome = try await run(stage, write)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(stage.cli.writes, [PromptInjection.pasteStart + Data("/goal resume".utf8) + PromptInjection.pasteEnd, Self.carriageReturn])
    XCTAssertFalse(stage.monitor.current.signals.machine.isBreakerOpen)
  }

  /// ⟲ The plain line on the goal's screen: not a byte. It would leave the goal paused.
  func testTheLineOnAGoalsScreenWritesNothing() async throws {
    let (stage, write) = try await goalStage(resume: .continueLine)
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.limitScreenChanged.text))
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ `/goal resume` on a plain limit's screen: not a byte.
  func testAGoalResumeOnAPlainScreenWritesNothing() async throws {
    let (stage, write) = try await goalStage()
    stage.look.everyOtherLook = try limitScreen("c-continue-due")
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.limitScreenChanged.text))
    XCTAssertEqual(stage.cli.writes, [])
  }

  /// ⟲ A screen that changed between the pre-flight and the paste: the first look passes, the look right before the first byte holds. Not a byte.
  func testAScreenThatChangedBeforeThePasteWritesNothing() async throws {
    let (stage, write) = try await goalStage()
    let plain = try limitScreen("c-continue-due")
    stage.look.atOtherLook = { [look = stage.look, looks = LookCount()] in
      if looks.next() == 2 { look.everyOtherLook = plain }
    }
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.limitScreenChanged.text))
    XCTAssertEqual(stage.cli.writes, [])
  }

  private final class LookCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
  }

  /// `shown` with its input box holding `text`, the caret at its end.
  private func withBox(_ text: String, on shown: PaneScreen) -> PaneScreen {
    var rows = shown.rows
    rows[shown.cursorRow] = text
    return PaneScreen(rows: rows, cursorRow: shown.cursorRow, cursorColumn: text.count, isCursorVisible: true, isAlternateScreen: true)
  }

  /// ⟲ The Enter fires only on the box holding exactly the command. After the paste it holds anything else, however little: no CR, the write ends uncertain, in those words.
  func testTheEnterHoldsWhenTheBoxHoldsAnythingElse() async throws {
    for text in ["› /goal resume x", "› /goal resum", "› x /goal resume", "› Ask Codex to do anything"] {
      let (stage, write) = try await goalStage()
      let other = withBox(text, on: try goalScreen("gr-goal-pasted"))
      stage.cli.afterWrite = { [look = stage.look] _ in look.everyOtherLook = other }
      let outcome = try await run(stage, write)
      XCTAssertEqual(outcome, .uncertain(WithholdReason.goalResumeNotInTheBox, enterSent: false), text)
      XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn), text)
      XCTAssertTrue(stage.monitor.current.signals.machine.isBreakerOpen, text)
    }
  }

  /// ⟲ Codex's slash popup, with the command whole under it (the rows are r09's): a limit screen no more. No CR: the write ends uncertain and holds.
  func testTheEnterHoldsWithAPopupOverTheBox() async throws {
    let (stage, write) = try await goalStage()
    let popup = try goalScreen("gp-typed-slash")
    let covered = withBox("› /goal resume", on: popup)
    stage.cli.afterWrite = { [look = stage.look] _ in look.everyOtherLook = covered }
    let outcome = try await run(stage, write)
    guard case .uncertain(_, let enterSent, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(enterSent)
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
  }

  /// ⟲ With no screen the box can't be read: the output is no proof, since the status row's own note holds the same words. The guard says so.
  func testNoScreenIsNoProofOfAGoalResume() throws {
    let injection = PromptInjection(line: .goalResume)
    let shown = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: Clock.at(0))
    let mark = shown.mark
    let drawn = shown.feeding(Data("Goal hit usage limits (/goal resume)".utf8), at: Clock.at(1))
    XCTAssertEqual(
      EchoCheck.problem(.whole, of: injection, kind: .limitContinue, provider: .codex, since: mark, terminal: drawn, screen: nil, boxBefore: nil), PasteChecks.cannotSee)
    XCTAssertEqual(
      EchoCheck.problem(.whole, of: injection, kind: .limitContinue, provider: .codex, since: mark, terminal: drawn, screen: try goalScreen("gr-goal-due"), boxBefore: nil),
      WithholdReason.goalResumeNotInTheBox, "the words on screen, in the note, and the box empty")
    XCTAssertNil(EchoCheck.problem(.whole, of: injection, kind: .limitContinue, provider: .codex, since: mark, terminal: drawn, screen: try goalScreen("gr-goal-pasted"), boxBefore: nil))
  }

  /// ⟲ The last look, after the guard passed: the box changed right before the byte. No CR.
  func testTheLastLookHoldsAGoalResumesEnter() async throws {
    let (stage, write) = try await goalStage()
    let other = withBox("› /goal resume x", on: try goalScreen("gr-goal-pasted"))
    stage.look.atLastLook = { _ in other }
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .uncertain(WithholdReason.goalResumeNotInTheBox, enterSent: false))
    XCTAssertFalse(stage.cli.writes.contains(Self.carriageReturn))
    XCTAssertGreaterThan(stage.look.lastLooks, 1, "it looks again before it gives up")
  }

  /// ⟲ The CR went in, and Codex wrote no `user.goal` record: uncertain, the breaker open. Corc doesn't type again.
  func testAGoalResumeWithNoRecordEndsUncertain() async throws {
    let (stage, write) = try await goalStage()
    stage.cli.isGoalRecorded = false
    let outcome = try await run(stage, write)
    XCTAssertEqual(outcome, .uncertain(WithholdReason.notRecorded, enterSent: true))
    XCTAssertTrue(stage.monitor.current.signals.machine.isBreakerOpen)
    XCTAssertEqual(stage.cli.writes.filter { $0 == Self.carriageReturn }.count, 1)
  }

  /// ⟲ D3, through the monitor: the hit the pane holds took its reset from the token count.
  func testTheMonitorsHitNamesTheTokenCountsReset() async throws {
    let (stage, due) = try await limitedStage()
    guard case .limitBlocked(let hit) = stage.monitor.current.signals.machine.state else { return XCTFail("not blocked") }
    XCTAssertEqual(hit.window, .weekly)
    XCTAssertEqual(try XCTUnwrap(hit.resetsAt).timeIntervalSince(due.due.addingTimeInterval(-60)), 0, accuracy: 1)
  }
}

// MARK: - A5 (CX6): a list open on an idle pane is a live hold, never a finding

extension CodexEnterRaceTests {
  /// ⟲ A5, mutant "a picker making a permanent stop": each captured picker open for 61 s on an idle, settled pane holds in the
  /// box's words, raises no finding, and the pane writes again once it closes. Before 60 s the hold keeps its own words.
  func testAPickerOpenFor61SecondsIsALiveHoldAndThePaneWritesAgain() async throws {
    let notFound = "Corc can't find Codex's input box on its screen."
    for name in ["e-model-picker", "e-resume-picker", "s-picker-open"] {
      let stage = try stage()
      let picker = try CodexScreenFixture.screen(name, in: Cx1Fixture.screensPath)
      stage.look.everyOtherLook = picker
      let first = try await run(stage)
      XCTAssertEqual(first, .notWritten(InjectionHold.codexScreenUnclear(.inputBoxHidden).text), name)
      stage.clock.advance(59)
      let early = try await run(stage)
      XCTAssertEqual(early, .notWritten(InjectionHold.codexScreenUnclear(.inputBoxHidden).text), "\(name) at 59 s")
      stage.clock.advance(2)
      let late = try await run(stage)
      XCTAssertEqual(late, .notWritten(notFound), "\(name) at 61 s")
      let signals = stage.monitor.current.signals
      XCTAssertEqual(signals.selfCheck.result, .passed, name)
      XCTAssertEqual(signals.writeGate(SignalSupport(isCodexWriteEnabled: true)), .allowed, name)
      XCTAssertEqual(stage.cli.writes, [], name)

      stage.look.everyOtherLook = stage.main
      let closed = try await run(stage)
      guard case .recorded = closed else { return XCTFail("\(name) after it closed: \(closed)") }
    }
  }

  /// ⟲ Mutant "the box's time survives its coming back": the 60 s count from when it last went out of sight.
  func testTheBoxComingBackStartsItsTimeOver() async throws {
    let stage = try stage()
    let picker = try CodexScreenFixture.screen("e-model-picker", in: Cx1Fixture.screensPath)
    stage.look.everyOtherLook = picker
    _ = try await run(stage)
    stage.clock.advance(50)
    stage.look.everyOtherLook = stage.main
    _ = await stage.pane.drain()
    stage.look.everyOtherLook = picker
    _ = await stage.pane.drain()
    stage.clock.advance(50)
    let outcome = try await run(stage)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.codexScreenUnclear(.inputBoxHidden).text))
  }

  /// ⟲ Mutant "any pane's box counts": a turn running hides nothing the owner needs told: its time doesn't run, and it starts
  /// only when the pane sits idle.
  func testATurnRunningCountsNoTimeForTheBox() throws {
    let stage = try stage()
    let picker = try CodexScreenFixture.screen("e-model-picker", in: Cx1Fixture.screensPath)
    try stage.cli.record("event_msg", ["type": "task_started", "turn_id": "t2", "root_turn_id": "t2", "model_context_window": 258_400])
    _ = stage.monitor.poll()
    let hidden = CodexScreenReading.cannotTell(.inputBoxHidden)
    XCTAssertEqual(stage.monitor.readingCodexScreen(hidden), hidden)
    stage.clock.advance(61)
    XCTAssertEqual(stage.monitor.readingCodexScreen(hidden), hidden, "\(picker.rows.count)")
  }

  /// ⟲ The CX7a review's gap (mutant "the real pane uses the plain look"): a Codex pane's own drain reads its idle box with Codex's look, so a fresh pane's first message stands on it.
  func testARealCodexPanesDrainStandsOnCodexsOwnLook() async throws {
    let stage = try stage(withFirstTurn: false)
    let idle = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["a-A-ready"])
    stage.look.everyOtherLook = idle
    let state = await stage.pane.drain()
    XCTAssertEqual(state.context.claudeBox?.box, .empty)
    let verdict = state.signals.machine.injectionVerdict(for: .message, now: state.now, context: state.context)
    XCTAssertFalse(verdict.holds.contains(.firstTurnPending), "\(verdict.holds)")
  }

  /// ⟲ A4: a pane with no turn yet. The machine's own first-turn hold stops the write (corc4's M6: an Enter could answer a trust
  /// dialog), and a write that stopped before its first byte leaves the pane its one write. Once a write's bytes went in, the
  /// pane's monitor keeps that for the generation, and the next write holds.
  func testAWriteThatStoppedBeforeItsFirstByteLeavesTheOneWrite() async throws {
    let stage = try stage(withFirstTurn: false)
    let support = SignalSupport(isCodexWriteEnabled: true)
    _ = await stage.pane.drain()
    XCTAssertEqual(stage.monitor.current.signals.writeGate(support), .allowed)
    let outcome = try await run(stage)
    XCTAssertEqual(outcome, .notWritten(InjectionHold.firstTurnPending.text))
    XCTAssertEqual(stage.monitor.current.signals.writeGate(support), .allowed)
    await stage.pane.noteBytesWentIn()
    guard case .paused(.selfCheckWaiting) = stage.monitor.current.signals.writeGate(support) else {
      return XCTFail("\(stage.monitor.current.signals.writeGate(support))")
    }
  }
}
