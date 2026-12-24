import AgentSignalsCore
import AppKit
import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// Blocker 4's live miss, end to end (driver-p3's tap, replayed 2026-10-15): pane A ran alone at 119 columns,
/// then a second pane opened and A was narrowed to 58x40. SwiftTerm 1.18.0 keeps an alternate-screen row's
/// old cells past the new edge, and Claude's 58-column frames erase only up to it, so the rows of Claude's
/// input box kept the wide layout's rule past column 58. Read whole, the box held the line and a stale tail:
/// `otherText` on every look, and every delivery into A held. Read up to the width
/// (`TerminalScreenRows`, the App's reading), the box holds exactly the line.
///
/// A real `TerminalView` takes the wide frame, the narrowing and then Claude 2.1.296's own bytes of the QA
/// pane (`w58x40`, up to the line's echo).
@MainActor
final class NarrowedPaneScreenTests: XCTestCase {
  private static let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SwiftTermContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SwiftTermContract
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/claude/lp-paste-echo-2.1.296")

  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
      }

      let capture: String
      let points: [Point]
    }

    let id: String
    let sender: String
    let captures: [Capture]
  }

  /// Claude's bytes of the QA pane up to the line's echo, and the line's write.
  private func captured() throws -> (bytes: [UInt8], injection: PromptInjection) {
    let points = try JSONDecoder().decode(Points.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("points.json")))
    let capture = try XCTUnwrap(points.captures.first { $0.capture == "w58x40" })
    let lineAt = try XCTUnwrap(capture.points.first { $0.screen == "w58x40-line" }).offset
    let bytes = [UInt8](try Data(contentsOf: Self.fixtures.appendingPathComponent("w58x40.pty")))
    let line = try capturedPreface(id: points.id, sender: points.sender)
    return (Array(bytes[..<lineAt]), PromptInjection(line: line))
  }

  private func feed(_ view: TerminalView, _ text: String) {
    view.feed(byteArray: Array(text.utf8)[...])
  }

  /// A pane that drew a full-width rule on every row of its alternate screen at `wide` columns, was resized
  /// to 58x40, and then took Claude's 58-column frames.
  private func pane(drawnAt wide: Int) throws -> (view: TerminalView, injection: PromptInjection) {
    let (bytes, injection) = try captured()
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.resize(cols: wide, rows: 40)
    feed(view, "\u{1B}[?1049h" + (1...40).map { "\u{1B}[\($0);1H" + String(repeating: "─", count: wide) }.joined())
    view.resize(cols: 58, rows: 40)
    view.feed(byteArray: bytes[...])
    return (view, injection)
  }

  /// The screen as the App reads it now (`TerminalScreenRows`), or — `whole` — as 3bad5b37 read it: every
  /// cell of each row.
  private func screen(_ view: TerminalView, whole: Bool = false) -> PaneScreen {
    let terminal = view.getTerminal()
    let rows =
      whole
      ? (0..<terminal.rows).map {
        terminal.getLine(row: $0)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true) ?? ""
      } : TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: true,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  /// The box rows that kept old cells past column 58: their indices, and the cells there that hold a rule.
  private func staleRows(_ view: TerminalView, in rows: ClosedRange<Int>) -> [Int] {
    let terminal = view.getTerminal()
    return rows.filter { row in
      guard let line = terminal.getLine(row: row), line.count > 58 else { return false }
      return (58..<line.count).contains { terminal.getCharacter(for: line[$0]) == "─" }
    }
  }

  /// ⟲ RED on 3bad5b37's reading: A's live miss. Narrowed from 119 columns, every row of the box keeps the
  /// wide rule past column 58 — the caret's row too. Read whole it is `otherText`, as on every live look;
  /// read up to the width, it is ours, the caret at the end of the line.
  func testAPaneNarrowedFromAWideLayoutReadsOurLine() throws {
    let (view, injection) = try pane(drawnAt: 119)
    let read = screen(view)
    XCTAssertEqual(read.cursorRow, 36)
    XCTAssertEqual(staleRows(view, in: 32...36), Array(32...36), "the box rows kept the wide rule past the edge")
    XCTAssertEqual(
      ScreenEcho.look(.line, of: injection, on: screen(view, whole: true), takesTextBefore: false), .unseen(.otherText),
      "read whole: the live miss")
    XCTAssertEqual(ScreenEcho.look(.line, of: injection, on: read, takesTextBefore: false), .shown(.ours))
    XCTAssertTrue(read.rows.allSatisfy { $0.count <= 58 })
  }

  /// ⟲ The caret's own row kept old cells past the edge (its length, as the caret check reads it, would be
  /// 119); read up to the width the caret stands right after the line's last character.
  func testOldCellsOnTheCaretRowAreNotRead() throws {
    let (view, _) = try pane(drawnAt: 119)
    let terminal = view.getTerminal()
    let cursor = terminal.getCursorLocation()
    XCTAssertEqual(terminal.getLine(row: cursor.y)?.count, 119)
    XCTAssertEqual(screen(view, whole: true).rows[cursor.y].count, 119)
    XCTAssertEqual(screen(view).rows[cursor.y].count, cursor.x)
  }

  /// ⟲ A pane widened to 58 from 40 has no old cells: the two readings are the same, and ours.
  func testAWidenedPaneReadsAsBefore() throws {
    let (view, injection) = try pane(drawnAt: 40)
    XCTAssertEqual(screen(view).rows, screen(view, whole: true).rows)
    XCTAssertEqual(ScreenEcho.look(.line, of: injection, on: screen(view), takesTextBefore: false), .shown(.ours))
  }

  /// ⟲ Still fail closed: the cut takes only cells the owner cannot see. A foreign character inside the
  /// width — Claude redrawing one cell of the line — still reads `otherText`.
  func testAForeignCharacterInsideTheWidthStillHolds() throws {
    let (view, injection) = try pane(drawnAt: 119)
    feed(view, "\u{1B}7\u{1B}[33;5HX\u{1B}8")
    XCTAssertEqual(ScreenEcho.look(.line, of: injection, on: screen(view), takesTextBefore: false), .unseen(.otherText))
  }
}
