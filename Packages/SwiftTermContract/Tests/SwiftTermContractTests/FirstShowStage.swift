import AppKit
import Foundation
import SessionAllocation
import SessionPaneCore
import SettingsCore
import SwiftTerm
import TerminalTheming
import XCTest

@testable import AgentSignalsCore

/// #89's stage: Codex 0.166.0's own frames (`Fixtures/codex-0166-first-show`: the real TUI on the harness's stand-in, zero real turns, captured by lane-unseen) played into a real `TerminalView` with no window,
/// read as `TerminalViewStore.screen(of:)` reads it, behind a real `AgentPaneMonitor`, `MonitorInjectionPane` and `PaneInjectionRunner`, on a fake clock. A pane's PTY starts at the capture's size. The first
/// show is what a first mount does: the view gets its real frame, SwiftTerm resizes its buffer and calls `sizeChanged`, and Codex's redraw comes `redrawSeconds` later, its own bytes for that moment.
struct FirstShowCapture {
  private struct Points: Decodable {
    let texts: [String: String]
    let threadName: String
    let captures: [String: [String: Int]]
  }

  private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/codex-0166-first-show")

  private static func points() throws -> Points {
    try JSONDecoder().decode(Points.self, from: Data(contentsOf: folder.appendingPathComponent("points.json")))
  }

  let bytes: [UInt8]
  let points: [String: Int]

  init(_ name: String) throws {
    bytes = [UInt8](try Data(contentsOf: Self.folder.appendingPathComponent("\(name).pty")))
    points = try XCTUnwrap(try Self.points().captures[name], name)
  }

  func offset(_ name: String) throws -> Int {
    try XCTUnwrap(points[name], name)
  }

  static func text(_ name: String) throws -> String {
    try XCTUnwrap(try points().texts[name], name)
  }

  static func threadName() throws -> String {
    try points().threadName
  }
}

final class FirstShowClock: @unchecked Sendable {
  private let lock = NSLock()
  private var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
  var now: Date { lock.withLock { time } }
  func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
}

/// Codex behind the PTY: what it prints is its capture's bytes, cut at the capture's points. Each paste brings the next echo, the first show brings the redraw, and a CR the turn, with its rollout records.
final class RecordedCodex: PaneOutputSource, PaneByteWriter, @unchecked Sendable {
  private let clock: FirstShowClock
  private let rolloutPath: String
  private let lock = NSLock()
  private var frames: [PaneOutput.Frame] = []
  private var due: [(at: Date, bytes: [UInt8])] = []
  private var composer = ""
  private var echoes: [[UInt8]]
  private let turn: [UInt8]
  private let redraw: [UInt8]
  private var written: [Data] = []
  private var turns = 1

  init(clock: FirstShowClock, rolloutPath: String, echoes: [[UInt8]], redraw: [UInt8], turn: [UInt8]) {
    self.clock = clock
    self.rolloutPath = rolloutPath
    self.echoes = echoes
    self.redraw = redraw
    self.turn = turn
  }

  var writes: [Data] { lock.withLock { written } }
  var writeCount: Int { lock.withLock { written.count } }

  func print(_ bytes: [UInt8]) {
    lock.withLock { append(bytes) }
  }

  private func append(_ bytes: [UInt8]) {
    frames.append(PaneOutput.Frame(sequence: UInt64(frames.count), bytes: Data(bytes), at: clock.now))
  }

  /// Text that came with no write of Corc's: the next echo in the capture, as the owner's own draft.
  func printNextEcho() {
    lock.withLock { if !echoes.isEmpty { append(echoes.removeFirst()) } }
  }

  /// The pane's size changed `redrawSeconds` before the redraw's last frame: Codex's bytes for the new size.
  func redraws(after seconds: TimeInterval) {
    lock.withLock { due.append((clock.now.addingTimeInterval(seconds), redraw)) }
  }

  /// One record, stamped `at` (now when nil), in the rollout or in the file at `path`.
  func record(_ type: String, _ payload: [String: Any], at: Date? = nil, in path: String? = nil) throws {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let object: [String: Any] = ["timestamp": formatter.string(from: at ?? clock.now), "type": type, "payload": payload]
    let line = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) + "\n"
    let file = path ?? rolloutPath
    if !FileManager.default.fileExists(atPath: file) { try Data().write(to: URL(fileURLWithPath: file)) }
    let handle = try XCTUnwrap(FileHandle(forWritingAtPath: file))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(line.utf8))
  }

  func recordTurn(prompt: String, at: Date? = nil, in path: String? = nil) throws {
    let id = "t\(turns)"
    turns += 1
    try record("event_msg", ["type": "task_started", "turn_id": id, "root_turn_id": id, "model_context_window": 258_400], at: at, in: path)
    try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": prompt]]], at: at, in: path)
    try record("event_msg", ["type": "token_count", "info": ["model_context_window": 258_400, "last_token_usage": ["total_tokens": 1_000]], "rate_limits": NSNull()], at: at, in: path)
    try record("event_msg", ["type": "task_complete", "turn_id": id, "last_agent_message": "S1-REPLY"], at: at, in: path)
  }

  func output(after cursor: UInt64?) -> PaneOutput {
    lock.withLock {
      let now = clock.now
      for frame in due where frame.at <= now { append(frame.bytes) }
      due.removeAll { $0.at <= now }
      let start = cursor.map { Int($0) + 1 } ?? 0
      return PaneOutput(frames: start < frames.count ? Array(frames[start...]) : [], missedFrames: false)
    }
  }

  var exitedAt: Date? { nil }

  func write(_ bytes: Data, within seconds: TimeInterval) throws {
    let sent: String? = lock.withLock {
      written.append(bytes)
      if bytes == Data([0x0D]) {
        defer { composer = "" }
        append(turn)
        return composer
      }
      composer += String(decoding: bytes.dropFirst(6).dropLast(6), as: UTF8.self)
      if !echoes.isEmpty { append(echoes.removeFirst()) }
      return nil
    }
    if let sent { try recordTurn(prompt: sent) }
  }
}

/// A pane's one view as `TerminalViewStore` holds it, with no window: its frames, its size and what a look reads.
@MainActor
final class FirstShowView: NSObject, @preconcurrency TerminalViewDelegate {
  private static var keptSuites: [TestDefaultsSuite] = []
  static let preferences: TerminalPreferences = {
    let suite = TestDefaultsSuite()
    keptSuites.append(suite)
    return TerminalPreferences(settings: SettingsStore(defaults: suite.defaults), minimumColumns: 8, minimumRows: 2) { _, size in NSFont(name: "Menlo-Regular", size: size)! }
  }()

  let view: TerminalView
  private let clock: FirstShowClock
  private let source: PaneOutputSource?
  private var cursor = CursorVisibilityTracker()
  private let feed = ViewFeed()
  private var fedCursor: UInt64?
  private var lastSizeChange: Date?
  private(set) var ptyColumns: Int
  private(set) var ptyRows: Int
  private(set) var sent = Data()
  private(set) var sizes: [String] = []
  /// Runs after a size change, as the debouncer and the PTY would.
  var onSizeChange: (() -> Void)?

  init(columns: Int, rows: Int, clock: FirstShowClock, source: PaneOutputSource?) {
    view = Self.preferences.makeTerminalView(cells: (columns, rows))
    ptyColumns = columns
    ptyRows = rows
    self.clock = clock
    self.source = source
    super.init()
    view.terminalDelegate = self
  }

  /// Feeds raw bytes, as the coordinator feeds a frame.
  func feedBytes(_ bytes: ArraySlice<UInt8>) {
    view.feed(byteArray: bytes)
    cursor = cursor.feeding(bytes)
  }

  /// The view takes every frame that came, on its main-queue turn.
  func takeFrames() {
    guard let source else { return }
    for frame in source.output(after: fedCursor).frames {
      feed.handed(at: 0)
      feedBytes(ArraySlice([UInt8](frame.bytes)))
      feed.took(bytes: frame.bytes.count, at: 0)
      feed.tookFrame(sequence: frame.sequence)
      fedCursor = frame.sequence
    }
  }

  /// What a first mount does: the frame that holds these cells.
  func firstShow(columns: Int, rows: Int) {
    let cell = Self.preferences.cellSize
    let reserve = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
    view.setFrameSize(NSSize(width: cell.width * CGFloat(columns) + reserve + 0.5, height: cell.height * CGFloat(rows)))
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    lastSizeChange = clock.now
    ptyColumns = newCols
    ptyRows = newRows
    sizes.append("\(newCols)x\(newRows)")
    onSizeChange?()
  }

  /// As `TerminalViewStore.screen(of:)` reads it.
  func screen() -> PaneScreen {
    let terminal = view.getTerminal()
    let found = terminal.getCursorLocation()
    let facts = ViewFacts(
      columns: terminal.cols, rows: terminal.rows, ptyColumns: ptyColumns, ptyRows: ptyRows, topVisibleRow: terminal.getTopVisibleRow(), bufferBase: 0,
      feed: feed.snapshot(at: 0), focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: cursor.isFocusReporting),
      secondsSinceSizeChange: lastSizeChange.map { clock.now.timeIntervalSince($0) })
    return PaneScreen(
      rows: TerminalScreenRows.rows(of: terminal), cursorRow: found.y, cursorColumn: found.x, isCursorVisible: cursor.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive, view: facts)
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
  func clipboardCopy(source: TerminalView, content: Data) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// A scratch defaults suite, kept for the test process's life: the preferences read it once.
final class TestDefaultsSuite {
  let defaults: UserDefaults

  init() {
    let name = "corc-first-show-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
  }
}

/// A Codex pane whose view has no window: a monitor over its frames and its rollout, and its first show, at a moment the test picks.
@MainActor
final class FirstShowStage {
  struct Show {
    /// The first show lands once this many of Corc's writes went in, at the `look`th look after that.
    let afterWrites: Int
    let look: Int
    let columns: Int
    let rows: Int
    /// The show lands before the view takes the frames that came: the echo of a paste, drawn for the old size, lands on a buffer of the new one, and only the redraw puts it right.
    var isBeforeFrames = false
  }

  /// How long after a size change Codex's redraw has come, measured on 0.166.0 (`ViewFacts.redrawSeconds`): 0.12 s of debounce, and its last frame 0.20 s on.
  static let redrawSeconds: TimeInterval = 0.2

  /// What the rollout held from before this launch, as a relaunched pane's does: the monitor scans it as history, and tails none of it.
  enum Earlier {
    case none
    /// The conversation's turns.
    case turns
    /// Its turns, and a sub-agent that ran to its end, as `resume_rows.py`'s conversation had (`/root/gaps_sub`): its own file is there, so nothing of it runs. `isV2`: that file says V2,
    /// so every sub-agent is proven V2 (`isEverySubAgentV2`); off, it doesn't say, as a V1 one's wouldn't.
    case subAgent(isV2: Bool)
  }

  /// When the earlier records were written: an hour before this launch.
  static let earlierSeconds: TimeInterval = 3_600

  let clock = FirstShowClock()
  let cli: RecordedCodex
  let monitor: AgentPaneMonitor
  let view: FirstShowView?
  let pane: MonitorInjectionPane
  private let home: URL
  private var show: Show?
  private var looksAfterWrites = 0
  private(set) var didShow = false
  private(set) var looks: [CodexScreenReading] = []
  private(set) var screenReads = 0

  /// `hasTurnThisLaunch`: Corc tailed a finished turn of this launch, so the machine's first-turn hold is answered. Off: nothing of this launch read yet, so only the look can answer it
  /// (not the product's `hasEarlierTurns`, which says the conversation is a resumed one: that's `earlier`). `isViewAtStart`: `PaneViewStart`'s rule; off, the pane has no screen to read, until a Show.
  init(
    capture: FirstShowCapture, echoes: [String], turn: String, start: (columns: Int, rows: Int), show: Show?, hasTurnThisLaunch: Bool = true, earlier: Earlier = .none,
    isViewAtStart: Bool = PaneViewStart.comesWithThePane(provider: .codex)
  ) throws {
    home = URL(fileURLWithPath: "/private/tmp/corc-first-show-\(UUID().uuidString)", isDirectory: true)
    let day = home.appendingPathComponent("sessions/2026/11/05", isDirectory: true)
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    let thread = "00000000-0000-4000-8000-00000000ab12"
    let rollout = day.appendingPathComponent("rollout-2026-11-05T00-00-00-\(thread).jsonl")
    try Data().write(to: rollout)
    try Data("{\"id\":\"\(thread)\",\"thread_name\":\"\(try FirstShowCapture.threadName())\",\"updated_at\":\"2026-11-05T00:00:00Z\"}\n".utf8)
      .write(to: home.appendingPathComponent("session_index.jsonl"))
    let spool = home.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)
    let bytes = capture.bytes
    var last = try capture.offset("after-turn")
    let first = last
    var segments: [String: [UInt8]] = [:]
    for name in Self.order(of: capture) {
      let end = try capture.offset(name)
      segments[name] = Array(bytes[last..<end])
      last = end
    }
    cli = RecordedCodex(
      clock: clock, rolloutPath: rollout.path, echoes: echoes.map { segments[$0] ?? [] }, redraw: segments["redrawn"] ?? [], turn: segments[turn] ?? [])
    let (clock, cli) = (clock, cli)
    let configuration = AgentPaneSignals.Configuration(
      agent: "00000000-0000-4000-8000-0000000000a1", generation: 1, subscription: Subscription(provider: .codex, workspace: .personal),
      spoolPath: spool.path, launchedAt: clock.now.addingTimeInterval(-60), launchVersion: "0.166.0", expectsStatusLine: false)
    monitor = AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: cli,
      spool: SharedSpool(path: spool.path, rolledPath: home.appendingPathComponent("signals.1.jsonl").path, capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), clock: { clock.now })
    let before = clock.now.addingTimeInterval(-Self.earlierSeconds)
    if case .none = earlier {
      try cli.record("session_meta", ["id": thread, "cwd": "/private/tmp/x", "cli_version": "0.166.0"])
    } else {
      try cli.record("session_meta", ["id": thread, "cwd": "/private/tmp/x", "cli_version": "0.166.0"], at: before)
      try cli.recordTurn(prompt: "S0-PROMPT first", at: before)
    }
    if case .subAgent(let isV2) = earlier { try Self.recordSubAgent(of: thread, cli: cli, day: day, at: before, isV2: isV2) }
    if hasTurnThisLaunch { try cli.recordTurn(prompt: "S0-PROMPT first") }
    cli.print(Array(bytes[0..<first]))
    monitor.followCLIFile(rollout.path, recordsFrom: clock.now.addingTimeInterval(-1))
    monitor.waitForCodexThreadReads()
    clock.advance(5)
    self.show = show
    view = isViewAtStart ? FirstShowView(columns: start.columns, rows: start.rows, clock: clock, source: cli) : nil
    view?.onSizeChange = { cli.redraws(after: Self.redrawSeconds) }
    let box = ScreenBox()
    pane = MonitorInjectionPane(
      monitor: monitor, writer: cli, support: { SignalSupport(isCodexWriteEnabled: true) }, arbiter: { .granted }, screen: { await box.read() })
    box.read = { [weak self] in self?.screen() }
  }

  deinit { try? FileManager.default.removeItem(at: home) }

  /// The sub-agent's records in the parent's rollout, as 0.166.0 writes them (`resume_rows.py`), and its own file in the same day's folder: V2's meta when `isV2`, else one that names no version.
  private static func recordSubAgent(of thread: String, cli: RecordedCodex, day: URL, at: Date, isV2: Bool) throws {
    let child = "00000000-0000-4000-8000-00000000ab13"
    try cli.record("response_item", ["type": "function_call", "namespace": "collaboration", "name": "spawn_agent", "call_id": "call_spawn"], at: at)
    try cli.record(
      "event_msg", ["type": "item_completed", "item": ["type": "SubAgentActivity", "id": "call_spawn", "kind": "started", "agent_thread_id": child, "agent_path": "/root/gaps_sub"]], at: at)
    let own = day.appendingPathComponent("rollout-2026-11-05T00-00-01-\(child).jsonl").path
    let spawn = ["thread_spawn": ["parent_thread_id": thread, "depth": 1, "agent_path": "/root/gaps_sub"] as [String: Any]]
    var meta: [String: Any] = ["id": child, "cli_version": "0.166.0", "source": ["subagent": spawn]]
    if isV2 { meta["multi_agent_version"] = "v2" }
    try cli.record("session_meta", meta, at: at, in: own)
    try cli.recordTurn(prompt: "GAPS-SUB-TASK do the thing", at: at, in: own)
  }

  /// The points after `after-turn`, in the order Codex printed them.
  private static func order(of capture: FirstShowCapture) -> [String] {
    let start = capture.points["after-turn"] ?? 0
    return capture.points.filter { $0.value > start }.sorted { $0.value < $1.value }.map(\.key)
  }

  /// A look, on the main queue: the frames that came first, then the show if it lands at this look.
  func screen() -> PaneScreen? {
    screenReads += 1
    guard let view else { return nil }
    var lands = false
    if let show, !didShow, cli.writeCount >= show.afterWrites {
      lands = looksAfterWrites >= show.look
      looksAfterWrites += 1
    }
    if lands, let show, show.isBeforeFrames {
      didShow = true
      view.firstShow(columns: show.columns, rows: show.rows)
    }
    view.takeFrames()
    if lands, let show, !didShow {
      didShow = true
      view.firstShow(columns: show.columns, rows: show.rows)
    }
    return view.screen()
  }

  func runner() -> PaneInjectionRunner {
    let clock = clock
    return PaneInjectionRunner { clock.advance($0) }
  }

  func run(_ write: AutomationWrite) async -> AutomationWriteOutcome {
    await runner().run(write, into: pane, writeAhead: FirstShowWriteAhead())
  }

  /// The box is empty, and nothing the owner did stands: what the rotation's look asks (`AgentSignalsService.unsentInput`).
  func unsentInput() -> UnsentInput? {
    let thread = monitor.current.signals.codexThread
    let look = ClaudeBoxLook(codexOn: screen(), hasHadSubAgent: thread.hasSubAgent, threadName: thread.threadName, isEverySubAgentV2: thread.isEverySubAgentV2, at: monitor.now())
    monitor.noteBoxLook(look)
    let signals = monitor.current.signals
    return signals.machine.unsentInput(now: clock.now, seen: look, terminal: signals.terminal)
  }

  /// The monitor's drain, as a tick's.
  func tick() {
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
  }

  func paste(_ text: String) -> Data {
    PromptInjection.pasteStart + Data(text.utf8) + PromptInjection.pasteEnd
  }
}

/// The screen closure's way to the stage, made after the pane it goes in.
private final class ScreenBox: @unchecked Sendable {
  var read: (@MainActor () -> PaneScreen?)?
  @MainActor func read() async -> PaneScreen? { read?() }
}

struct FirstShowWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
