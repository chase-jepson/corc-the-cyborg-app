import SwiftTerm
import XCTest
@testable import TerminalTheming

/// lane-prec (blocker 4): a pane's rows are read up to the terminal's current width. SwiftTerm 1.18.0's
/// alternate screen keeps a narrowed row's old cells past the new edge; the normal screen reflows and does
/// not.
final class TerminalScreenRowsTests: XCTestCase {
  private final class Quiet: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
  }

  private let delegate = Quiet()

  private func terminal(columns: Int, rows: Int) -> Terminal {
    Terminal(delegate: delegate, options: TerminalOptions(cols: columns, rows: rows))
  }

  private func feed(_ terminal: Terminal, _ text: String) {
    terminal.feed(buffer: Array(text.utf8)[...])
  }

  /// ⟲ A wide alternate screen narrowed: the rows keep their old cells past the edge, and the reading stops
  /// at the edge — a row Claude redrew at the new width reads as Claude drew it.
  func testANarrowedAlternateScreenIsReadUpToItsWidth() {
    let wide = terminal(columns: 30, rows: 4)
    feed(wide, "\u{1B}[?1049h\u{1B}[H" + String(repeating: "─", count: 30) + "\u{1B}[2;1H" + String(repeating: "q", count: 30))
    wide.resize(cols: 12, rows: 4)
    feed(wide, "\u{1B}[2;1H\u{1B}[2K❯ our text")
    XCTAssertTrue(wide.isCurrentBufferAlternate)
    XCTAssertEqual(wide.getLine(row: 1)?.count, 30, "SwiftTerm kept the old cells")
    let whole = wide.getLine(row: 1)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true) ?? ""
    XCTAssertTrue(whole.hasPrefix("❯ our text"), whole)
    XCTAssertTrue(whole.hasSuffix(String(repeating: "q", count: 18)), "read whole, the old tail shows: \(whole)")
    let rows = TerminalScreenRows.rows(of: wide)
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows[0], String(repeating: "─", count: 12))
    XCTAssertTrue(rows[1].hasPrefix("❯ our text"), rows[1])
    XCTAssertFalse(rows[1].contains("q"), rows[1])
    XCTAssertLessThanOrEqual(rows[1].count, 12)
  }

  /// ⟲ The normal screen reflows on a narrowing: nothing past the edge to cut, and the reading is the same.
  func testANarrowedNormalScreenHasNoOldCells() {
    let normal = terminal(columns: 30, rows: 4)
    feed(normal, String(repeating: "y", count: 10))
    normal.resize(cols: 12, rows: 4)
    XCTAssertLessThanOrEqual(normal.getLine(row: 0)?.count ?? 0, 12)
    XCTAssertEqual(TerminalScreenRows.rows(of: normal)[0], String(repeating: "y", count: 10))
  }

  /// ⟲ A widened screen has no old cells: the reading is the whole row, as before.
  func testAWidenedScreenReadsWhole() {
    let narrow = terminal(columns: 12, rows: 4)
    feed(narrow, "\u{1B}[?1049h\u{1B}[H" + String(repeating: "z", count: 12))
    narrow.resize(cols: 30, rows: 4)
    feed(narrow, "\u{1B}[1;13H" + String(repeating: "w", count: 18))
    XCTAssertEqual(TerminalScreenRows.rows(of: narrow)[0], String(repeating: "z", count: 12) + String(repeating: "w", count: 18))
  }

  /// ⟲ A wide character's second cell is skipped, and one that ends at the edge is read whole.
  func testAWideCharacterAtTheEdgeIsReadOnce() {
    let screen = terminal(columns: 6, rows: 2)
    feed(screen, "\u{1B}[?1049h\u{1B}[Habcd漢")
    XCTAssertEqual(TerminalScreenRows.rows(of: screen)[0], "abcd漢")
  }

  /// ⟲ V1q (lane-nul): a cell nothing was written to since an erase reads as a space. SwiftTerm reads it as
  /// U+0000, and Claude Code 2.1.303 skips blank cells with cursor moves: `CSI n G` in its input box, `CSI n C`
  /// in its flow (`❯ Say` NUL `ok.` read with SwiftTerm's defaults).
  func testACellSkippedAfterAnEraseReadsAsASpace() {
    let screen = terminal(columns: 20, rows: 3)
    feed(screen, "\u{1B}[?1049h\u{1B}[H\u{1B}[2J❯ Say\u{1B}[7Gok.\u{1B}[2;1H\u{1B}[2Kab\u{1B}[2Ccd\u{1B}[3;4Hx")
    let defaults = screen.getLine(row: 0)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
    XCTAssertEqual(defaults, "❯ Say\u{0}ok.", "SwiftTerm's own reading of the skipped cell")
    let rows = TerminalScreenRows.rows(of: screen)
    XCTAssertEqual(rows, ["❯ Say ok.", "ab  cd", "   x"])
    XCTAssertFalse(rows.joined().unicodeScalars.contains("\u{0}"), "a NUL in \(rows)")
  }

  /// ⟲ The cell after a wide character is still skipped when empty cells follow it: SwiftTerm skips that cell by
  /// its code, before the reading turns an empty cell into a space.
  func testAWideCharacterBeforeSkippedCellsIsReadOnce() {
    let screen = terminal(columns: 10, rows: 2)
    feed(screen, "\u{1B}[?1049h\u{1B}[H漢\u{1B}[5Gx")
    XCTAssertEqual(TerminalScreenRows.rows(of: screen)[0], "漢  x")
  }

  /// The characters SwiftTerm 1.18.0 keeps in its terminal's grapheme table: each is more than one BMP scalar, so
  /// its cell holds the table's index (V1r).
  private static let graphemeTableCharacters: [(name: String, text: String)] = [
    ("an emoji outside the BMP", "\u{1F680}"),
    ("an emoji with its presentation selector", "\u{2764}\u{FE0F}"),
    ("a ZWJ sequence", "\u{1F469}\u{200D}\u{1F4BB}"),
    ("a letter and a combining mark", "e\u{0301}"),
    ("a wide CJK character outside the BMP", "\u{20BB7}"),
  ]

  /// ⟲ V1r (lane-graph): a character from SwiftTerm's grapheme table reads as itself, as the view draws it
  /// (`Terminal.getCharacter(for:)`), mid-row and at a row's end, and the cell after a wide one is still skipped.
  /// SwiftTerm's own cell reading (`CharData.getCharacter`) reads the table's index as a space: an owner's draft
  /// of one emoji, the caret clicked before it, read as Claude's empty box.
  func testACharacterFromTheGraphemeTableReadsAsItself() {
    for (name, text) in Self.graphemeTableCharacters {
      let screen = terminal(columns: 12, rows: 3)
      feed(screen, "\u{1B}[?1049h\u{1B}[H❯ \(text)x\u{1B}[2;1H❯ \(text)")
      let defaults = screen.getLine(row: 0)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
      XCTAssertEqual(defaults, "❯  x", "\(name): SwiftTerm's own reading of the cell")
      XCTAssertEqual(TerminalScreenRows.rows(of: screen), ["❯ \(text)x", "❯ \(text)", ""], name)
    }
  }

  /// ⟲ A wide character from the grapheme table with empty cells after it: its second cell is skipped, the empty
  /// ones read as spaces.
  func testAWideGraphemeBeforeSkippedCellsIsReadOnce() {
    let screen = terminal(columns: 10, rows: 2)
    feed(screen, "\u{1B}[?1049h\u{1B}[H\u{1B}[2J\u{1F680}\u{1B}[5Gx")
    XCTAssertEqual(TerminalScreenRows.rows(of: screen)[0], "\u{1F680}  x")
  }
}
