import AgentSignalsCore
import AppKit
import SwiftTerm
import XCTest

/// lane-prec, suspect (2) of the 10-12 live miss: `TerminalViewStore.screen(of:)` reads each row with
/// `getLine(row:)` (SwiftTerm counts it from `yDisp`, the top visible row) and the cursor with
/// `getCursorLocation()` (counted from `yBase`, the cursor's own origin). They name the same row only while
/// `yDisp == yBase`. On SwiftTerm 1.18.0's alternate screen — the only screen `ScreenEcho` reads — the two
/// never part: it has no scrollback, so a scroll recycles its rows in place, a resize trims what it adds,
/// and a view scroll is clamped to row 0. Off the alternate screen they do part when the owner scrolls back;
/// `ScreenEcho` never reads there (`.notAlternate`, `.notSeen`).
///
/// The proof is a probe: a character written at the cursor (cursor saved and restored around it) must show
/// on the row and column the cursor names, read as the App reads its rows.
@MainActor
final class ScreenOriginTests: XCTestCase {
  private let columns = 58
  private let rows = 40

  private func paneView() -> TerminalView {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.resize(cols: columns, rows: rows)
    return view
  }

  private func feed(_ view: TerminalView, _ text: String) {
    view.feed(byteArray: Array(text.utf8)[...])
  }

  /// Rows of text, each ending in CR LF: at the screen's bottom every one scrolls it a row.
  private func lines(_ count: Int, _ tag: String) -> String {
    (0..<count).map { "\(tag) \($0)\r\n" }.joined()
  }

  /// Whether a probe written at the cursor shows where the App's read puts the cursor: on the row
  /// `getLine(row: y)` returns, at column x. The cursor is moved off a pending wrap first.
  private func cursorSharesTheRowsOrigin(_ view: TerminalView, file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let terminal = view.getTerminal()
    var cursor = terminal.getCursorLocation()
    if cursor.x >= terminal.cols - 1 {
      feed(view, "\r")
      cursor = terminal.getCursorLocation()
    }
    feed(view, "\u{1B}7\u{1B}[7m#\u{1B}[0m\u{1B}8")
    let shown = terminal.getLine(row: cursor.y)?.translateToString(trimRight: false) ?? ""
    let cells = Array(shown)
    return cursor.x < cells.count && cells[cursor.x] == "#"
  }

  /// SwiftTerm's `yBase`, read the way the App reads it: the buffer's line count less the rows.
  private func bufferBase(_ view: TerminalView) -> Int {
    let terminal = view.getTerminal()
    let count = ViewFacts.lineCount(atLeast: terminal.rows) { terminal.bufferLine(atRow: $0) != nil }
    return count - terminal.rows
  }

  private func assertOneOrigin(_ view: TerminalView, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
    let terminal = view.getTerminal()
    XCTAssertTrue(terminal.isCurrentBufferAlternate, step, file: file, line: line)
    XCTAssertEqual(terminal.getTopVisibleRow(), 0, "\(step): yDisp", file: file, line: line)
    XCTAssertEqual(bufferBase(view), 0, "\(step): yBase", file: file, line: line)
    XCTAssertTrue(cursorSharesTheRowsOrigin(view), "\(step): the probe is not where the cursor says", file: file, line: line)
  }

  /// ⟲ (2) cleared: on the alternate screen the rows and the cursor share one origin through everything a
  /// paste can wait out — output that scrolls the screen hundreds of rows, a scroll region, the owner's
  /// scroll wheel, and resizes (the cursor at the bottom, so a shrink pushes rows off the top).
  func testOnTheAlternateScreenTheRowsAndTheCursorShareOneOrigin() {
    let view = paneView()
    feed(view, lines(300, "shell"))
    // The owner scrolled the shell back before Claude took the alternate screen.
    view.scrollUp(lines: 50)
    XCTAssertGreaterThan(bufferBase(view) - view.getTerminal().getTopVisibleRow(), 0, "the normal screen did not scroll back")
    feed(view, "\u{1B}[?1049h\u{1B}[H\u{1B}[2J")
    assertOneOrigin(view, "entered")
    feed(view, lines(500, "claude"))
    assertOneOrigin(view, "500 rows of output")
    feed(view, "\u{1B}[5;30r\u{1B}[30;1H" + lines(80, "region") + "\u{1B}[r")
    assertOneOrigin(view, "a scroll region")
    view.scrollUp(lines: 20)
    assertOneOrigin(view, "the owner scrolled up")
    feed(view, lines(10, "more"))
    view.scrollDown(lines: 5)
    assertOneOrigin(view, "the owner scrolled down")
    for (cols, rows) in [(58, 20), (80, 45), (40, 12), (58, 40), (115, 40), (58, 40)] {
      feed(view, "\u{1B}[\(view.getTerminal().rows);1H" + lines(3, "bottom"))
      view.resize(cols: cols, rows: rows)
      assertOneOrigin(view, "resized to \(cols)x\(rows)")
      feed(view, lines(45, "after \(cols)x\(rows)"))
      assertOneOrigin(view, "output after \(cols)x\(rows)")
    }
  }

  /// ⟲ The probe can fail: off the alternate screen, with the owner scrolled back, `getLine(row:)` reads
  /// scrollback while the cursor counts from the live screen — the split suspect (2) names. `ScreenEcho`
  /// never reads such a screen (`ClaudePasteEchoTests.testAPaneOffTheAlternateScreenIsNotRead`). The App's
  /// `yBase` read gives the gap exactly.
  func testOffTheAlternateScreenAScrolledBackViewSplitsThem() {
    let view = paneView()
    feed(view, lines(300, "shell"))
    XCTAssertEqual(bufferBase(view), view.getTerminal().getTopVisibleRow())
    XCTAssertTrue(cursorSharesTheRowsOrigin(view))
    view.scrollUp(lines: 7)
    let terminal = view.getTerminal()
    XCTAssertFalse(terminal.isCurrentBufferAlternate)
    XCTAssertEqual(bufferBase(view) - terminal.getTopVisibleRow(), 7)
    XCTAssertFalse(cursorSharesTheRowsOrigin(view))
  }

  /// The line count search against a known count, from 0 rows to past a doubling.
  func testTheLineCountSearchFindsTheBuffersEnd() {
    for count in [0, 1, 2, 39, 40, 41, 79, 80, 81, 1_000, 10_040, 50_040] {
      var probes = 0
      let found = ViewFacts.lineCount(atLeast: 40) { row in
        probes += 1
        return row < count
      }
      XCTAssertEqual(found, count)
      XCTAssertLessThan(probes, 64, "\(count)")
    }
  }
}
