import AgentSignalsCore
import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// V1q (lane-nul) against SwiftTerm itself. Claude Code 2.1.303's own output, from lane-nul's zero-spend captures
/// behind a LIVE headless SwiftTerm 1.18.0 that answered Claude's queries as a CommandOS pane does
/// (`Fixtures/claude-2-1-303-live/*.pty`; the `-nok` captures left the kitty-flags query unanswered), replays into a
/// SwiftTerm terminal of each size. Claude 2.1.303 skips blank cells with cursor moves (`CSI n G`, `CSI n C`), and
/// SwiftTerm reads a cell nothing was written to since an erase as U+0000. At each look:
/// - `TerminalScreenRows` reads exactly the rows the live SwiftTerm showed, every empty cell a space: no NUL;
/// - the readers say what the capture showed, read as the App reads its view (`TerminalViewStore.screen(of:)`):
///   `ScreenEcho` (the box before a write; CommandOS's message write: the line, the whole write, Deliver Now),
///   `ClaudeBoxLook`, and `ClaudeViewReader` (`main`, the teammate's view).
/// `docs/evidence/v1q-claude-live-screen-nul-2026-10-18.md`.
final class ClaudeLiveScreenRowsTests: XCTestCase {
  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
        let rows: [String]
        let cursor: [Int]
        let nulCellsOnMain: Int
      }

      let capture: String
      let columns: Int
      let rows: Int
      let kittyQueryAnswered: Bool
      let points: [Point]
    }

    let id: String
    let nonce: String
    let sender: String
    let body: String
    let captures: [Capture]
  }

  /// What the readers say at one look: the box before a write, and the conversation on screen.
  private struct Readings: Equatable {
    let before: ScreenEcho.Before
    let view: ClaudeViewReading
  }

  /// The message write's three readings: the line, the whole write, Deliver Now (the whole write with the text
  /// before it).
  private struct WriteReadings: Equatable {
    let line: ScreenEcho.Reading
    let whole: ScreenEcho.Reading
    let deliverNow: ScreenEcho.Reading
  }

  /// Every look of every shape, by look name. A capture with no agent reads `noList`; a team capture reads its view.
  private static let expected: [String: Readings] = [
    "k8-idle": Readings(before: .empty, view: .noList),
    "k8-typed": Readings(before: .notEmpty, view: .noList),
    "k8-after-turn": Readings(before: .empty, view: .noList),
    "k7-before-1a": Readings(before: .empty, view: .noList),
    "k7-before-1b": Readings(before: .notEmpty, view: .noList),
    "k7-after-1b": Readings(before: .notEmpty, view: .noList),
    "k7-after-turn": Readings(before: .empty, view: .noList),
    "k10-main-idle": Readings(before: .empty, view: .main),
    "k10-main-idle-2": Readings(before: .empty, view: .main),
    "k10-mate-view": Readings(before: .notEmpty, view: .teammate(name: "v1o-mate")),
    "k10-back-main": Readings(before: .empty, view: .main),
  ]

  /// The message write at each look of the write shape (K7): nothing of it before the paste; the line alone after
  /// the preface; the whole write after the body.
  private static let expectedWrite: [String: WriteReadings] = [
    "k7-before-1a": WriteReadings(line: .notShown, whole: .notShown, deliverNow: .notShown),
    "k7-before-1b": WriteReadings(line: .ours, whole: .lineOnly, deliverNow: .lineOnly),
    "k7-after-1b": WriteReadings(line: .notOnlyOurs, whole: .ours, deliverNow: .ours),
    "k7-after-turn": WriteReadings(line: .notShown, whole: .notShown, deliverNow: .notShown),
  ]

  private static func fixture(_ name: String) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return try Data(
      contentsOf: root.appendingPathComponent("Fixtures").appendingPathComponent("claude-2-1-303-live")
        .appendingPathComponent(name))
  }

  private static func points() throws -> Points {
    try JSONDecoder().decode(Points.self, from: try fixture("points.json"))
  }

  /// Each look of each capture, the terminal fed Claude's output up to it.
  private func eachLook(_ body: (Points.Capture, Points.Capture.Point, HeadlessClaudeTerminal) throws -> Void) throws {
    let points = try Self.points()
    XCTAssertEqual(points.captures.count, 8)
    XCTAssertEqual(points.captures.filter { !$0.kittyQueryAnswered }.map(\.capture), ["k8-80-nok", "k7-58-nok", "k10-120-nok"])
    for capture in points.captures {
      let bytes = [UInt8](try Self.fixture("\(capture.capture).pty"))
      let terminal = HeadlessClaudeTerminal(columns: capture.columns, rows: capture.rows)
      var fed = 0
      for point in capture.points {
        terminal.feed(bytes[fed..<point.offset])
        fed = point.offset
        try body(capture, point, terminal)
      }
      XCTAssertEqual(fed, bytes.count, capture.capture)
    }
  }

  /// ⟲ Every look: the rows read exactly as the live SwiftTerm showed them, each empty cell a space — at every
  /// look of every capture, with the kitty-flags query answered or not. On `main` dedcdc4a each look's rows held
  /// NUL cells (the fixture's `nulCellsOnMain`: 13 to 179 a look).
  func testTheRowsReadAsTheLiveScreenShowedThem() throws {
    var looks = 0
    var nulCellsOnMain = 0
    try eachLook { capture, point, terminal in
      let rows = TerminalScreenRows.rows(of: terminal.terminal)
      let name = "\(capture.capture) \(point.screen)"
      XCTAssertFalse(rows.contains { $0.unicodeScalars.contains("\u{0}") }, "\(name): a NUL in the rows")
      XCTAssertEqual(rows, point.rows, name)
      let cursor = terminal.terminal.getCursorLocation()
      XCTAssertEqual([cursor.y, cursor.x], point.cursor, name)
      XCTAssertTrue(terminal.terminal.isCurrentBufferAlternate, name)
      looks += 1
      nulCellsOnMain += point.nulCellsOnMain
    }
    XCTAssertEqual(looks, 30)
    XCTAssertGreaterThan(nulCellsOnMain, 0, "the captures hold the cells main read as NUL")
  }

  /// ⟲ Every look: the readers say what the capture showed — the empty box at idle and after a turn, the typed
  /// draft, CommandOS's message write (the line, then the whole write) at 58 and 115 columns, the main conversation
  /// with `⏺ main` and the teammate's view after a click on its row.
  func testTheReadersReadEveryLiveLook() throws {
    let points = try Self.points()
    let body = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(points.body).get(), nonce: points.nonce).get()
    let write = try PromptInjection.make(
      line: try capturedPreface(id: points.id, sender: points.sender), body: body
    ).get()
    var writes = 0
    try eachLook { capture, point, terminal in
      let name = "\(capture.capture) \(point.screen)"
      let screen = terminal.paneScreen()
      let want = try XCTUnwrap(Self.expected[point.screen], name)
      let hasAgents = capture.capture.hasPrefix("k10")
      XCTAssertEqual(ScreenEcho.before(on: screen), want.before, "\(name) before")
      XCTAssertEqual(ClaudeBoxLook(on: screen, at: Date()).box, want.before, "\(name) box look")
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: hasAgents, isProvenLayout: true), want.view, "\(name) view")
      guard let wantWrite = Self.expectedWrite[point.screen] else { return }
      XCTAssertEqual(ScreenEcho.read(.line, of: write, on: screen, takesTextBefore: false), wantWrite.line, "\(name) line")
      XCTAssertEqual(ScreenEcho.read(.whole, of: write, on: screen, takesTextBefore: false), wantWrite.whole, "\(name) whole")
      XCTAssertEqual(
        ScreenEcho.read(.whole, of: write, on: screen, takesTextBefore: true), wantWrite.deliverNow, "\(name) Deliver Now")
      writes += 1
    }
    XCTAssertEqual(writes, 4 * 3)
  }
}

/// A pane's terminal as the App holds it, with no view, its engine open to the test: SwiftTerm, and the cursor
/// tracker fed the same bytes in the same order (`PaneTerminalCoordinator.feed`).
final class HeadlessClaudeTerminal: TerminalDelegate {
  private(set) var terminal: Terminal!
  private var tracker = CursorVisibilityTracker()

  init(columns: Int, rows: Int) {
    terminal = Terminal(delegate: self, options: TerminalOptions(cols: columns, rows: rows))
  }

  func feed(_ bytes: ArraySlice<UInt8>) {
    terminal.feed(buffer: bytes)
    tracker = tracker.feeding(bytes)
  }

  /// The screen as `TerminalViewStore.screen(of:)` reads it.
  func paneScreen() -> PaneScreen {
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: tracker.isCursorVisible,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  func send(source: Terminal, data: ArraySlice<UInt8>) {}
}
