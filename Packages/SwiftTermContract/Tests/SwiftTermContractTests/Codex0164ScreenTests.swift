import AgentSignalsCore
import Foundation
import SessionAllocation
import SwiftTerm
import TerminalTheming
import XCTest

/// CX1: Codex 0.164.0's own output (`Fixtures/codex-0164-*.pty`, lane-cx1's zero-spend capture: the real TUI, a local
/// stand-in, 120x40 unless a screen says otherwise) replays into a SwiftTerm terminal. At each captured screen, the rows
/// as the App reads them (`TerminalScreenRows`), the cursor tracker's state and the terminal's alternate screen match
/// AgentSignalsCore's fixture (`codex/cx1-0164-screens.txt`, read at capture time through the same vendored terminal).
/// So the screen table in `Codex0164ReplayTests` is what a real pane reads, and any drift in SwiftTerm or the row reader
/// shows up here by the screen's name.
final class Codex0164ScreenTests: XCTestCase {
  private struct Points: Decodable {
    struct Point: Decodable {
      let screen: String
      let offset: Int
    }

    let columns: Int
    let rows: Int
    let points: [Point]
  }

  private struct Shot {
    var rows: [String] = []
    var cursorRow = 0
    var cursorColumn = 0
    var isHidden = false
    var columns = 0
    var lines = 0
  }

  private static func fixture(_ name: String) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return try Data(contentsOf: root.appendingPathComponent("Fixtures").appendingPathComponent(name))
  }

  private static func shots(file: String = "cx1-0164-screens.txt") throws -> [String: Shot] {
    let path = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // SwiftTermContractTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // SwiftTermContract
      .deletingLastPathComponent()  // Packages
      .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/codex/\(file)")
    var shots: [String: Shot] = [:]
    var name: String?
    var shot = Shot()
    for row in try String(contentsOf: path, encoding: .utf8).components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        name = String(row.dropFirst(6).prefix { $0 != ":" })
        shot = Shot()
      } else if let current = name, row.hasPrefix("cursor: ") {
        var fields: [String: String] = [:]
        for pair in row.dropFirst(8).split(separator: " ") {
          let parts = pair.split(separator: "=", maxSplits: 1)
          if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
        }
        shot.cursorRow = (Int(fields["row"] ?? "") ?? 0) - 1
        shot.cursorColumn = (Int(fields["col"] ?? "") ?? 0) - 1
        shot.isHidden = fields["hidden"] == "True"
        let size = (fields["size"] ?? "").split(separator: "x").compactMap { Int($0) }
        shot.columns = size.first ?? 0
        shot.lines = size.last ?? 0
        shots[current] = shot
        name = nil
      } else if name != nil, row.count >= 3, row.dropFirst(2).first == "|" {
        shot.rows.append(String(row.dropFirst(3)))
      }
    }
    return shots
  }

  /// Replays one capture and checks each of its screens. A screen of another size was taken after a resize: the
  /// terminal resizes first, as in the run, and then takes the redraw's bytes.
  private func replay(
    _ capture: String, expecting count: Int, screens: String = "cx1-0164-screens.txt", version: String = "0164", file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let bytes = [UInt8](try Self.fixture("codex-\(version)-\(capture).pty"))
    let points = try JSONDecoder().decode(Points.self, from: try Self.fixture("codex-\(version)-\(capture)-points.json"))
    XCTAssertEqual(points.points.count, count, "the points moved", file: file, line: line)
    let shots = try Self.shots(file: screens)
    let screen = HeadlessCodexPane(columns: points.columns, rows: points.rows)
    var fed = 0
    for point in points.points {
      let shot = try XCTUnwrap(shots[point.screen], point.screen, file: file, line: line)
      screen.feed(bytes[fed..<point.offset], resizedTo: shot.columns, rows: shot.lines)
      fed = point.offset
      let read = screen.paneScreen()
      XCTAssertEqual(read.rows, shot.rows, point.screen, file: file, line: line)
      XCTAssertEqual(read.cursorRow, shot.cursorRow, point.screen, file: file, line: line)
      XCTAssertEqual(read.cursorColumn, shot.cursorColumn, point.screen, file: file, line: line)
      XCTAssertEqual(read.isCursorVisible, !shot.isHidden, point.screen, file: file, line: line)
      XCTAssertTrue(read.isAlternateScreen, point.screen, file: file, line: line)
    }
  }

  /// ⟲ The turns session: the production write, a stream, the exec overlay, Esc, /compact.
  func testTheTurnsReplay() throws { try replay("turns", expecting: 10) }

  /// ⟲ A sub-agent's view, the picker and the cuts at 80, 60 and 40 columns.
  func testTheSubAgentScreensReplay() throws { try replay("sub", expecting: 22) }

  /// ⟲ The pickers and the effort animation's frames, frame by frame.
  func testTheEffortAnimationReplays() throws { try replay("effort", expecting: 14) }

  /// ⟲ The exec, patch and MCP tool overlays.
  func testTheOverlaysReplay() throws { try replay("overlay", expecting: 4) }

  /// ⟲ The elicitation form, whose cursor shows in a row that looks like input.
  func testTheElicitationFormReplays() throws { try replay("form", expecting: 3) }

  /// ⟲ The limit's banner and the hint row's warning.
  func testTheLimitScreensReplay() throws { try replay("limit", expecting: 3) }

  // MARK: CX3: the approval overlays

  private static let overlayScreens = "cx3-0164-overlay-screens.txt"

  /// ⟲ CX3's captures replay as captured: each kind at each width, the forms, a sub-agent's approvals, Tab and a paste at an overlay.
  func testTheCX3OverlayCapturesReplay() throws {
    try replay("cx3-shapes", expecting: 25, screens: Self.overlayScreens)
    try replay("cx3-forms", expecting: 18, screens: Self.overlayScreens)
    try replay("cx3-sub", expecting: 9, screens: Self.overlayScreens)
    try replay("cx3-more", expecting: 15, screens: Self.overlayScreens)
    try replay("cx3-mix", expecting: 11, screens: Self.overlayScreens)
  }

  /// What the reader says at every frame's end, as Codex wrote them: `ESC[?2026l` closes a frame. Each run of the same reading is one
  /// entry. The terminal resizes where the capture did.
  private func overlayReadings(_ capture: String, screens: String) throws -> [String] {
    try readings(capture, screens: screens) { shown in
      switch CodexOverlayLook(on: shown).reading {
      case .shows(let kind): kind.rawValue
      case .noOverlay: "none"
      case .cannotTell: nil
      }
    }
  }

  /// `word` at every frame's end; nil says nothing at that frame.
  private func readings(_ capture: String, screens: String, version: String = "0164", word: (PaneScreen) -> String?) throws -> [String] {
    let bytes = [UInt8](try Self.fixture("codex-\(version)-\(capture).pty"))
    let points = try JSONDecoder().decode(Points.self, from: try Self.fixture("codex-\(version)-\(capture)-points.json"))
    let shots = try Self.shots(file: screens)
    let screen = HeadlessCodexPane(columns: points.columns, rows: points.rows)
    let frameEnd = Array("\u{1B}[?2026l".utf8)
    var words: [String] = []
    func read() {
      guard let said = word(screen.paneScreen()) else { return }
      if words.last != said { words.append(said) }
    }
    var fed = 0
    var segments: [(end: Int, columns: Int, rows: Int)] = []
    for point in points.points {
      let shot = try XCTUnwrap(shots[point.screen], point.screen)
      segments.append((point.offset, shot.columns, shot.lines))
    }
    segments.append((bytes.count, segments.last?.columns ?? points.columns, segments.last?.rows ?? points.rows))
    for segment in segments {
      var start = fed
      var index = fed
      while index + frameEnd.count <= segment.end {
        if bytes[index..<(index + frameEnd.count)].elementsEqual(frameEnd) {
          index += frameEnd.count
          screen.feed(bytes[start..<index], resizedTo: segment.columns, rows: segment.rows)
          start = index
          read()
        } else {
          index += 1
        }
      }
      screen.feed(bytes[start..<segment.end], resizedTo: segment.columns, rows: segment.rows)
      fed = segment.end
    }
    return words
  }

  /// ⟲ D1's sweep, at every frame of every 0.164 capture that has no overlay: not one reads as an approval. A false positive would hide a
  /// draft. And each capture with overlays shows them in order, as they came and went.
  func testEveryFrameOfEveryCaptureReadsAsItShould() throws {
    for capture in ["turns", "sub", "effort", "limit", "overlay", "form"] {
      let words = try overlayReadings(capture, screens: "cx1-0164-screens.txt")
      let expected: [String]
      switch capture {
      case "turns": expected = ["none", "exec", "none"]
      // O3 and O4: each an MCP tool's approval; O4's then asks its form.
      case "overlay": expected = ["none", "exec", "none", "patch", "none", "mcpTool", "none", "mcpTool", "none", "form", "none"]
      case "form": expected = ["none", "form", "none"]
      default: expected = ["none"]
      }
      XCTAssertEqual(words, expected, capture)
    }
    XCTAssertEqual(try overlayReadings("cx3-sub", screens: Self.overlayScreens), ["none", "exec", "none", "patch", "none"])
    // A resize to 60 and to 40: the terminal takes its new width before Codex's redraw, so frames read as none until it comes (fail closed).
    // So: the form at 120 and 80, at 60, at 40 and back through its text field, then the second form.
    XCTAssertEqual(
      try overlayReadings("cx3-mix", screens: Self.overlayScreens), ["none", "form", "none", "form", "none", "form", "none", "form", "none"])
    XCTAssertEqual(
      try overlayReadings("cx3-shapes", screens: Self.overlayScreens), ["none", "exec", "none", "exec", "none", "patch", "none", "mcpTool", "none"])
    XCTAssertEqual(try overlayReadings("cx3-more", screens: Self.overlayScreens), ["none", "exec", "none", "mcpTool", "none", "mcpTool", "none"])
  }

  // MARK: CX5: the limit screens

  private static let limitScreens = "cx5-0164-limit-screens.txt"

  /// ⟲ CX5's captures replay as captured: the 429 at each width and height, a pane that opened at 80x24, the wait, the typed continue, a goal, a sub-agent's overlay over the limit.
  func testTheCX5LimitCapturesReplay() throws {
    try replay("cx5-widths", expecting: 11, screens: Self.limitScreens)
    try replay("cx5-fresh", expecting: 1, screens: Self.limitScreens)
    try replay("cx5-wait", expecting: 7, screens: Self.limitScreens)
    try replay("cx5-continue", expecting: 5, screens: Self.limitScreens)
    try replay("cx5-goal", expecting: 3, screens: Self.limitScreens)
    try replay("cx5-overlay", expecting: 4, screens: Self.limitScreens)
    try replay("cx5-goalresume", expecting: 5, screens: Self.limitScreens)
    try replay("cx5-goalpopup", expecting: 17, screens: Self.limitScreens)
  }

  private func limitReadings(_ capture: String, screens: String = limitScreens) throws -> [String] {
    try readings(capture, screens: screens) { shown in
      switch CodexLimitShapes.read(shown) {
      case .limitShown(isBoxIdle: true): "limit"
      case .limitShown(isBoxIdle: false): "limit, text in the box"
      case .goalLimitShown(isBoxIdle: true): "goal"
      case .goalLimitShown(isBoxIdle: false): "goal, text in the box"
      case .goalPausedByOwner: "paused"
      case .notCaptured: "none"
      }
    }
  }

  /// ⟲ D4's sweep at every frame: no frame of any other capture reads as a limit, and each capture with one shows it as it came and went. A frame a resize leaves half drawn says no.
  func testTheLimitReaderAtEveryFrameOfEveryCapture() throws {
    for capture in ["turns", "sub", "effort", "overlay", "form"] {
      XCTAssertEqual(try limitReadings(capture, screens: "cx1-0164-screens.txt"), ["none"], capture)
    }
    for capture in ["cx3-shapes", "cx3-forms", "cx3-sub", "cx3-more", "cx3-mix"] {
      XCTAssertEqual(try limitReadings(capture, screens: Self.overlayScreens), ["none"], capture)
    }
    // The typed prompt after the limit, then the turn it starts.
    XCTAssertEqual(try limitReadings("limit", screens: "cx1-0164-screens.txt"), ["none", "limit", "limit, text in the box", "none"])
    XCTAssertEqual(try limitReadings("cx5-fresh"), ["none", "limit", "none"])
    // The limit, Corc's paste, the resumed turn; a second limit; the quit.
    XCTAssertEqual(try limitReadings("cx5-continue"), ["none", "limit", "limit, text in the box", "none", "limit", "none"])
    // A goal at its limit, its own shape; the typed line, whose turn leaves its note but no limit under it.
    XCTAssertEqual(try limitReadings("cx5-goal"), ["none", "goal", "goal, text in the box", "none"])
    // The goal's limit; Corc's paste of `/goal resume`, no popup at any frame; the goal's own turn; its next limit; the quit.
    XCTAssertEqual(try limitReadings("cx5-goalresume"), ["none", "goal", "goal, text in the box", "none", "goal", "none"])
    // Each width; the cut at 30 and the popup, typed: none; the whole command, typed, then pasted twice, each erased; `/goal pause` going in: none; the paused goal: paused; `/goal resume` going in: none; from it: its limit again; the quit.
    XCTAssertEqual(
      try limitReadings("cx5-goalpopup"),
      ["none", "goal", "none", "goal", "none", "goal, text in the box", "goal", "goal, text in the box", "goal", "goal, text in the box", "goal", "none", "paused", "none", "goal", "none"])
    // The limit; Esc; a draft typed and erased; `/model`, its picker; back; `/status`.
    XCTAssertEqual(try limitReadings("cx5-wait"), ["none", "limit", "none", "limit", "limit, text in the box", "limit", "none", "limit", "none"])
    // Each width and height; the first row off a short pane's screen; back.
    XCTAssertEqual(try limitReadings("cx5-widths"), ["none", "limit", "none", "limit", "none"])
    // The limit; a sub-agent's approval over it; Esc; the quit.
    XCTAssertEqual(try limitReadings("cx5-overlay"), ["none", "limit", "none", "limit", "none"])
  }

  /// ⟲ The phase as Corc sees it, through a real TUI's bytes (the live row): each frame's look goes to a pane's fold as the screen watch's
  /// does. The exec overlay reads Waiting, Esc ends it, the answers end theirs, and a Codex pane asks its owner at each.
  func testThePhaseFollowsARealTUIsOverlays() throws {
    let bytes = [UInt8](try Self.fixture("codex-0164-overlay.pty"))
    let points = try JSONDecoder().decode(Points.self, from: try Self.fixture("codex-0164-overlay-points.json"))
    let screen = HeadlessCodexPane(columns: points.columns, rows: points.rows)
    var signals = AgentPaneSignals(
      .init(
        agent: "cx3", generation: 1, subscription: .codexPersonal, spoolPath: "/private/tmp/corc-cx3-no-spool",
        launchedAt: Date(timeIntervalSince1970: 0), launchVersion: "0.164.0", expectsStatusLine: false))
    let frameEnd = Array("\u{1B}[?2026l".utf8)
    var seen: [String] = []
    var asked = 0
    var start = 0
    var index = 0
    var clock = Date(timeIntervalSince1970: 1)
    while index + frameEnd.count <= bytes.count {
      guard bytes[index..<(index + frameEnd.count)].elementsEqual(frameEnd) else {
        index += 1
        continue
      }
      index += frameEnd.count
      screen.feed(bytes[start..<index], resizedTo: points.columns, rows: points.rows)
      start = index
      clock = clock.addingTimeInterval(0.01)
      let step = signals.notingCodexLook(CodexOverlayLook(on: screen.paneScreen()), at: clock)
      signals = step.signals
      asked += step.events.filter(\.asksOwner).count
      let word = signals.machine.state == .awaitingPermission ? "waiting" : "other"
      if seen.last != word { seen.append(word) }
    }
    // Exec (Esc), patch (Enter), an MCP tool (Enter), an MCP tool (Enter), its form (Enter).
    XCTAssertEqual(seen, ["other", "waiting", "other", "waiting", "other", "waiting", "other", "waiting", "other", "waiting", "other"])
    XCTAssertEqual(asked, 5)
  }

  // MARK: #86: a goal at its limit in narrow panes (Codex 0.166.0)

  private static let narrowGoalScreens = "narrowgoal-0166-screens.txt"
  private static let narrowGoalCaptures: [(String, Int, String?)] = [
    ("titled", 21, "Fix the login bug"), ("side", 20, "Fix the login bug"), ("untitled", 5, nil), ("cjk", 13, "修复登录页面 checkout bug"),
    ("emoji", 13, "Fix 🐛 in the login flow"), ("combining", 13, "Cafe\u{301} menu fix"), ("ellipsis", 11, "Fix it…"), ("waitplain", 5, "Wait… what"),
    ("planfirst", 11, "Fix the login bug"), ("pursuing", 12, "Fix the login bug"),
  ]

  /// ⟲ The narrow-goal captures replay as captured: each width, Corc's paste, a draft, `/side`, Plan mode, the paused goal, and titles with wide characters, a
  /// combining mark and a `…`. So the rows `CodexNarrowGoalTests` reads are what a real pane reads.
  func testTheNarrowGoalCapturesReplay() throws {
    for (capture, count, _) in Self.narrowGoalCaptures {
      try replay("ng-\(capture)", expecting: count, screens: Self.narrowGoalScreens, version: "0166")
    }
  }

  /// A wide character, as Corc's rows hold it: one character for two columns.
  private static func isWide(_ character: Character) -> Bool {
    character.unicodeScalars.contains {
      $0.properties.isEmojiPresentation || (0x2E80...0x9FFF).contains($0.value) || (0xAC00...0xD7A3).contains($0.value) || (0xFF00...0xFF60).contains($0.value)
    }
  }

  /// ⟲ #86's rule at every frame of every narrow-goal capture, through SwiftTerm: no frame reads as the main conversation while a `/side` conversation shows (its
  /// box's words or its hint), with or without this write's first word; no cut row with a wide character in it reads as main; no frame with Plan mode on its status
  /// row reads as a plain limit (review-narrowgoal MED-1); and the goal's limit screen at 65 columns reads as main, as the fix means.
  func testTheNarrowGoalRuleAtEveryFrame() throws {
    var mainAtNarrowGoal = 0
    for (capture, _, title) in Self.narrowGoalCaptures {
      let problems = try readings("ng-\(capture)", screens: Self.narrowGoalScreens, version: "0166") { shown in
        guard shown.rows.count >= 2 else { return nil }
        let status = shown.rows[shown.rows.count - 2]
        let isSide = shown.rows[shown.rows.count - 1].contains("Side from") || shown.rows.contains { $0.hasPrefix("› Ask a follow-up question") }
        if case .limitShown = CodexLimitShapes.read(shown), status.contains("Plan mode") { return "the plain line under Plan mode: \(status)" }
        for own in [nil, "/goal"] as [String?] {
          let reading = CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: title, ownWriteStart: own, folder: "/private/tmp/corc-cx/ng/repo")
          guard reading == .mainConversation else { continue }
          if isSide { return "side read as main: \(status)" }
          if status.contains("…"), status.contains(where: Self.isWide) { return "wide cut read as main: \(status)" }
          if own == nil, capture == "titled", status.count == 63, status.hasSuffix("… Goal hit usage limits (/goal resume)") { mainAtNarrowGoal += 1 }
        }
        return nil
      }
      XCTAssertEqual(problems, [], capture)
    }
    XCTAssertGreaterThan(mainAtNarrowGoal, 0, "the goal's limit at 65 columns reads as main at some frame")
  }
}

/// A pane's terminal as the App holds it, with no view (as `HeadlessCodexScreen`), and a resize when a capture had one.
private final class HeadlessCodexPane: TerminalDelegate {
  private var terminal: Terminal!
  private var tracker = CursorVisibilityTracker()
  private var columns: Int
  private var lines: Int

  init(columns: Int, rows: Int) {
    self.columns = columns
    lines = rows
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
  }

  func feed(_ bytes: ArraySlice<UInt8>, resizedTo columns: Int, rows: Int) {
    if columns != self.columns || rows != lines {
      terminal.resize(cols: columns, rows: rows)
      self.columns = columns
      lines = rows
    }
    terminal.feed(buffer: bytes)
    tracker = tracker.feeding(bytes)
  }

  func paneScreen() -> PaneScreen {
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: tracker.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  func showCursor(source: Terminal) {}
  func hideCursor(source: Terminal) {}
  func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

/// Recorded PTY output from the public Codex 0.171.0 composer. Idle and paste cases ran offline
/// without submitting a turn. Limit cases used a loopback provider that returned HTTP 429.
final class CodexI10NativeComposerTests: XCTestCase {
  private let folder = "Fixtures/codex-0171-i10"

  private func bytes(_ name: String) throws -> [UInt8] {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return [UInt8](try Data(contentsOf: root.appendingPathComponent(folder).appendingPathComponent(name)))
  }

  private func screen(_ bytes: ArraySlice<UInt8>, width: Int, height: Int = 40) -> PaneScreen {
    let pane = HeadlessCodexPane(columns: width, rows: height)
    pane.feed(bytes, resizedTo: width, rows: height)
    return pane.paneScreen()
  }

  func testNative0171SmallLimitScreensHoldBeforeAnyContinuePaste() throws {
    let cases = [("limit-pro-27x40", 27, 40), ("limit-plus-30x40", 30, 40), ("limit-pro-80x14", 80, 14)]
    for (name, width, height) in cases {
      let data = try bytes(name + ".pty")
      let shown = screen(data[...], width: width, height: height)
      XCTAssertEqual(shown.rows.count, height, name)
      XCTAssertTrue(shown.isAlternateScreen, name)
      XCTAssertTrue(shown.isCursorVisible, name)
      XCTAssertFalse(shown.isRedrawing, name)
      let words = shown.rows.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(words.contains("You’ve hit your usage limit."), name)
      XCTAssertEqual(shown.rows[shown.cursorRow], "› Ask Codex to do anything", name)
      XCTAssertEqual(CodexLimitShapes.read(shown), .notCaptured, name)
    }
  }

  func testNativeIdlePlaceholderAndFooterBoundary() throws {
    let full = "› Ask Codex to do anything"
    for width in [20, 25, 26, 27, 30, 40, 80] {
      let raw = try bytes("idle-\(width).pty")
      let shown = screen(raw[...], width: width)
      XCTAssertEqual(shown.rows.count, 40)
      XCTAssertTrue(shown.rows.allSatisfy { $0.count <= width }, "\(width): a row cannot exceed its pane")
      XCTAssertTrue(shown.isAlternateScreen)
      XCTAssertTrue(shown.isCursorVisible)
      let prompt = shown.rows[shown.cursorRow]
      if width < 27 {
        XCTAssertEqual(prompt, String(full.prefix(width - 1)), "\(width): Codex reserves the final cell")
        XCTAssertEqual(CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: nil), .cannotTell(.inputBoxHidden), "\(width): the footer wraps")
        XCTAssertFalse(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: false, threadName: nil), "\(width)")
      } else {
        XCTAssertEqual(prompt, full, "\(width)")
        XCTAssertEqual(CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: nil), .mainConversation, "\(width)")
        XCTAssertTrue(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: false, threadName: nil), "\(width)")
      }
    }
  }

  func testNativeLinePasteEchoAtAdmittedNeighboringWidths() throws {
    let nonce = "0123456789abcdef"
    let due = Date(timeIntervalSince1970: 1_000)
    let write = try XCTUnwrap(AutomationWrite.limitContinue(LimitContinueClearance(due: due, resume: .continueLine), nonce: nonce))
    let line = write.injection.line.text
    for (width, beforeBytes) in [(27, 2692), (30, 2699), (40, 2714)] {
      let raw = try bytes("paste-\(width).pty")
      XCTAssertGreaterThan(raw.count, beforeBytes)
      let prior = screen(raw[..<beforeBytes], width: width)
      XCTAssertEqual(CodexScreenReader.read(prior, hasHadSubAgent: false, threadName: nil), .mainConversation, "\(width): before the paste")
      var output = TerminalModeTracker().feeding(Data(raw[..<beforeBytes]), at: due)
      let mark = output.mark
      output = output.feeding(Data(raw[beforeBytes...]), at: due)
      let echoed = try XCTUnwrap(output.visibleText(since: mark))
      XCTAssertTrue(echoed.filter { !$0.isWhitespace }.lowercased().contains(nonce), "\(width): the echo kept the marker")
      let pasted = screen(raw[...], width: width)
      XCTAssertEqual(CodexScreenReader.read(pasted, hasHadSubAgent: false, threadName: nil, ownWriteStart: "Corc"), .mainConversation, "\(width): after the paste")
      let first = try XCTUnwrap(pasted.rows.firstIndex { $0.hasPrefix("› Corc resume") })
      XCTAssertTrue(pasted.rows[first].hasPrefix("› "))
      let followingRows = pasted.rows[(first + 1)...pasted.cursorRow]
      XCTAssertTrue(followingRows.allSatisfy { $0.hasPrefix("  ") })
      // Codex indents wrapped words by two cells. Preserve every space inside each displayed row.
      let displayedText = ([pasted.rows[first].dropFirst(2)] + followingRows.map { $0.dropFirst(2) })
        .joined(separator: " ")
      XCTAssertEqual(displayedText, line, "\(width): the wrapped words reconstruct the Continue line")
    }
  }
}

/// A native 0.164.0 limit Continue. The runner withheld Return after a resize. No more keys were sent.
final class CodexLimitResizeDraftTests: XCTestCase {
  func testTheUnsubmittedLineAppearsAfterRedrawAndSurvivesWidening() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let capture = root.appendingPathComponent("Fixtures/codex-0164-limit-resize-draft.pty")
    let raw = [UInt8](try Data(contentsOf: capture))
    let pane = HeadlessCodexPane(columns: 120, rows: 40)
    // Offsets at the native resize, the runner's last look and the completed narrow redraw.
    let resized = 5789
    let held = 5822
    let redrawn = 7225
    guard raw.count > redrawn else { return XCTFail("The wide redraw is missing") }
    pane.feed(raw[..<resized], resizedTo: 120, rows: 40)
    XCTAssertEqual(CodexLimitShapes.read(pane.paneScreen()), .limitShown(isBoxIdle: true))
    pane.feed(raw[resized..<held], resizedTo: 30, rows: 40)
    XCTAssertEqual(CodexLimitShapes.read(pane.paneScreen()), .notCaptured)

    let nonce = "0123456789abcdef"
    let clearance = LimitContinueClearance(due: .distantPast, resume: .continueLine)
    let write = try XCTUnwrap(AutomationWrite.limitContinue(clearance, nonce: nonce))
    pane.feed(raw[held..<redrawn], resizedTo: 30, rows: 40)
    let narrow = pane.paneScreen()
    let start = try XCTUnwrap(narrow.rows.firstIndex(of: "› Corc resume"))
    guard start < narrow.cursorRow else { return XCTFail("The resume line should wrap to the cursor") }
    let remaining = narrow.rows[(start + 1)...narrow.cursorRow]
    XCTAssertTrue(remaining.allSatisfy { $0.hasPrefix("  ") })
    let draft = ([narrow.rows[start].dropFirst(2)] + remaining.map { $0.dropFirst(2) }).joined(separator: " ")
    XCTAssertEqual(draft, write.injection.line.text)

    pane.feed(raw[redrawn...], resizedTo: 120, rows: 40)
    let wide = pane.paneScreen()
    XCTAssertEqual(wide.rows[wide.cursorRow], "› " + write.injection.line.text)
  }
}
