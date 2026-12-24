import Foundation
import SwiftTerm
import TerminalTheming
import XCTest

/// Vendor/SwiftTerm patch 0001 (lane-swiftterm, 2026-10-22), cell by cell on a headless terminal: an emoji
/// modifier (a skin tone, U+1F3FB–1F3FF) joins only an emoji modifier base right before it; alone it is a color
/// swatch two cells wide (UTS #51 ED-13; the rule upstream SwiftTerm adopted in 1.99.0). SwiftTerm 1.18.0 joined a
/// lone tone to whatever cell stood left of the cursor and kept that cell's width, and dropped it when there was
/// none: behind Claude 2.1.303 the tone went into the no-break space after the prompt mark (Claude moves its caret
/// before it draws a draft), the view kept a stale swatch in column 1, and the cursor stood two columns short of
/// Claude's. Each case reads a cell's scalars and width, and the cursor. Other combining scalars (U+20E3, U+0301)
/// are unchanged: they still join the cell left of the cursor, as in VTE and upstream SwiftTerm.
/// `docs/evidence/v1r-claude-message-graphemes-2026-10-18.md`, "SwiftTerm patch 0001".
final class EmojiModifierCellsTests: XCTestCase {
  private static let mark = "\u{276F}"
  private static let noBreakSpace = "\u{A0}"
  private static let tone = "\u{1F3FD}"
  private static let raisedHand = "\u{270B}"
  private static let thumbsUp = "\u{1F44D}"
  private static let esc = "\u{1B}"

  /// A fresh terminal fed each of `writes` as one write, in order.
  private func pane(_ writes: [[UInt8]], columns: Int = 20, rows: Int = 3) -> HeadlessClaudeTerminal {
    let pane = HeadlessClaudeTerminal(columns: columns, rows: rows)
    for write in writes { pane.feed(write[...]) }
    return pane
  }

  private func pane(_ writes: String..., columns: Int = 20, rows: Int = 3) -> HeadlessClaudeTerminal {
    pane(writes.map { Array($0.utf8) }, columns: columns, rows: rows)
  }

  /// Row `row`'s first `count` cells, each as its scalars in hex joined by `+`, a slash and its width: `"A0/1"`,
  /// `"1F3FD/2"`; the cell after a wide character reads `"0/0"`.
  private func cells(_ pane: HeadlessClaudeTerminal, row: Int = 0, count: Int) throws -> [String] {
    let terminal = pane.terminal!
    let line = try XCTUnwrap(terminal.getLine(row: row))
    return (0..<count).map { column in
      let cell = line[column]
      let scalars = terminal.getCharacter(for: cell).unicodeScalars.map { String($0.value, radix: 16, uppercase: true) }
      return scalars.joined(separator: "+") + "/\(cell.width)"
    }
  }

  private func cursor(_ pane: HeadlessClaudeTerminal) -> [Int] {
    let location = pane.terminal.getCursorLocation()
    return [location.y, location.x]
  }

  /// ⟲ Claude's shape: the mark and its no-break space, a cursor move, then a lone tone. The tone is its own
  /// two-cell swatch at the cursor and the no-break space stays itself; the row reads as the view draws it. In one
  /// write, and with the tone's bytes split across two writes, the same. On 1.18.0 the tone went into the no-break
  /// space (`A0+1F3FD/1`) and the cursor did not move.
  func testALoneToneAfterACursorMoveIsItsOwnSwatch() throws {
    let want = ["276F/1", "A0/1", "1F3FD/2", "0/0", "78/1", "0/1"]
    let toneBytes = Array(Self.tone.utf8)
    let shapes: [(String, HeadlessClaudeTerminal)] = [
      ("after CSI 3 G", pane(Self.mark + Self.noBreakSpace, Self.esc + "[3G", Self.tone + "x")),
      (
        "after Claude's own move",
        pane(Self.mark + Self.noBreakSpace, Self.esc + "[H\r" + Self.esc + "[2C" + Self.tone + "x")
      ),
      ("in one write", pane(Self.mark + Self.noBreakSpace + Self.tone + "x")),
      (
        "its bytes split",
        pane([Array((Self.mark + Self.noBreakSpace).utf8) + toneBytes[..<2], Array(toneBytes[2...]) + Array("x".utf8)])
      ),
    ]
    for (name, pane) in shapes {
      XCTAssertEqual(try cells(pane, count: 6), want, name)
      XCTAssertEqual(cursor(pane), [0, 5], name)
      XCTAssertEqual(
        TerminalScreenRows.rows(of: pane.terminal)[0], Self.mark + Self.noBreakSpace + Self.tone + "x", name)
    }
  }

  /// ⟲ A lone tone with no cell before it (column 0, or after an empty cell) is shown, two cells wide. On 1.18.0 it
  /// was dropped: nothing on screen, and the `x` took its place.
  func testALoneToneWithNoCellBeforeItIsShown() throws {
    let atStart = pane(Self.tone + "x")
    XCTAssertEqual(try cells(atStart, count: 4), ["1F3FD/2", "0/0", "78/1", "0/1"])
    XCTAssertEqual(cursor(atStart), [0, 3])
    let afterEmpty = pane(Self.esc + "[3G" + Self.tone + "x")
    XCTAssertEqual(try cells(afterEmpty, count: 6), ["0/1", "0/1", "1F3FD/2", "0/0", "78/1", "0/1"])
    XCTAssertEqual(cursor(afterEmpty), [0, 5])
  }

  /// ⟲ Two lone tones are two swatches; a tone after a base that already has one is a swatch of its own (the cell's
  /// last scalar is the modifier, not a base). On 1.18.0 both went into the cell before them.
  func testATonesOwnCellIsNeverABase() throws {
    let twoTones = pane(Self.mark + Self.noBreakSpace + Self.tone + Self.tone + "x")
    XCTAssertEqual(try cells(twoTones, count: 7), ["276F/1", "A0/1", "1F3FD/2", "0/0", "1F3FD/2", "0/0", "78/1"])
    XCTAssertEqual(cursor(twoTones), [0, 7])
    let modifiedHand = pane(Self.raisedHand + Self.tone + Self.tone + "x")
    XCTAssertEqual(try cells(modifiedHand, count: 5), ["270B+1F3FD/2", "0/0", "1F3FD/2", "0/0", "78/1"])
    XCTAssertEqual(cursor(modifiedHand), [0, 5])
  }

  /// ⟲ A tone right after an emoji modifier base joins it, as before: in one write, across two writes, and when a
  /// cursor move puts the cursor right after a wide base (the join reads the cell left of the cursor).
  func testAToneJoinsTheEmojiBaseBeforeIt() throws {
    let want = ["270B+1F3FD/2", "0/0", "78/1", "0/1"]
    for (name, pane) in [
      ("one write", pane(Self.raisedHand + Self.tone + "x")),
      ("two writes", pane(Self.raisedHand, Self.tone + "x")),
    ] {
      XCTAssertEqual(try cells(pane, count: 4), want, name)
      XCTAssertEqual(cursor(pane), [0, 3], name)
    }
    let moved = pane(Self.thumbsUp + Self.esc + "[1G" + Self.esc + "[3G" + Self.tone + "x")
    XCTAssertEqual(try cells(moved, count: 4), ["1F44D+1F3FD/2", "0/0", "78/1", "0/1"])
    XCTAssertEqual(cursor(moved), [0, 3])
  }

  /// ⟲ The same rules on a screen that has scrolled (review-swiftterm S1): a shell's or Codex's normal screen, whose
  /// rows sit after its scrollback in the buffer. The cell left of the cursor is read at the cursor's buffer row, never
  /// at the screen row of the same number (there, an old `✋` from the scrollback would take the lone tone).
  func testTheRulesHoldOnAScrolledScreen() throws {
    let lines = String(repeating: Self.raisedHand + "\r\n", count: 8) + "a\r\n" + Self.raisedHand + Self.tone + "x\r\n"
    let scrolled = pane(lines + "b" + Self.tone + "y", rows: 5)
    let row = cursor(scrolled)[0]
    XCTAssertEqual(row, 4, "11 lines on 5 rows: 6 in the scrollback")
    XCTAssertEqual(
      try cells(scrolled, row: row - 1, count: 3), ["270B+1F3FD/2", "0/0", "78/1"], "a tone after its base")
    XCTAssertEqual(try cells(scrolled, row: row, count: 4), ["62/1", "1F3FD/2", "0/0", "79/1"], "a lone tone")
  }

  /// ⟲ A lone tone that does not fit before the right edge wraps like any wide character. On 1.18.0 it was dropped.
  func testALoneToneAtTheRightEdgeWraps() throws {
    let edge = pane(Self.esc + "[20G" + Self.tone + "x")
    XCTAssertEqual(try cells(edge, count: 20).last, "0/1", "the last column stays empty")
    XCTAssertEqual(try cells(edge, row: 1, count: 4), ["1F3FD/2", "0/0", "78/1", "0/1"])
    XCTAssertEqual(cursor(edge), [1, 3])
  }

  /// Pin, a residual left on purpose: a narrow emoji modifier base (☝ U+261D, one cell) takes its tone into that one
  /// cell, as on 1.18.0. Bun.stringWidth counts `☝🏽` as 2 (v1r evidence, residuals; not proven to be Claude's own
  /// measure). A change here must be a decision, not a side effect.
  func testANarrowBaseKeepsItsToneInOneCell() throws {
    let narrow = pane("\u{261D}" + Self.tone + "x")
    XCTAssertEqual(try cells(narrow, count: 3), ["261D+1F3FD/1", "78/1", "0/1"])
    XCTAssertEqual(cursor(narrow), [0, 2])
  }

  /// Pins, unchanged by patch 0001: a combining enclosing keycap and a combining acute still join the cell left of
  /// the cursor, a cursor move or not (SwiftTerm 1.18.0, VTE and upstream SwiftTerm agree; xterm differs). Behind
  /// Claude a lone one joins the no-break space and the box reads `notEmpty` until Claude redraws: it fails closed.
  /// Leaving it out would make that box look empty with the owner's draft in it.
  func testOtherCombiningScalarsStillJoinTheCellBeforeTheCursor() throws {
    let keycap = "\u{20E3}"
    let acute = "\u{301}"
    let shapes: [(String, HeadlessClaudeTerminal, [String])] = [
      ("A + keycap", pane("A" + keycap + "x"), ["41+20E3/1", "78/1", "0/1"]),
      (
        "keycap after a move", pane(Self.mark + Self.noBreakSpace, Self.esc + "[3G" + keycap + "x"),
        ["276F/1", "A0+20E3/1", "78/1"]
      ),
      ("# keycap sequence", pane("#\u{FE0F}" + keycap + "x"), ["23+FE0F+20E3/2", "0/0", "78/1"]),
      ("acute after moves", pane("e" + Self.esc + "[1G" + Self.esc + "[2G" + acute + "x"), ["65+301/1", "78/1", "0/1"]),
      (
        "acute after a move", pane(Self.mark + Self.noBreakSpace, Self.esc + "[3G" + acute + "x"),
        ["276F/1", "A0+301/1", "78/1"]
      ),
    ]
    for (name, pane, want) in shapes {
      XCTAssertEqual(try cells(pane, count: want.count), want, name)
    }
  }
}
