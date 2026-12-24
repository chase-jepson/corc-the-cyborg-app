import SwiftTerm

/// The rows a SwiftTerm terminal shows, as plain text: the one reading of a pane's screen that the App's
/// screen checks (`TerminalViewStore.screen(of:)`: the paste rule's `ScreenEcho`, `CodexScreenReader`) and
/// every test and replay that stands in for them use.
///
/// Each row is cut at the terminal's CURRENT width (blocker 4, lane-prec 2026-10-15). SwiftTerm 1.18.0 keeps
/// an alternate-screen row's old cells when the terminal narrows (that buffer does not reflow), and an
/// erase reaches only the new width: a pane that ran wide and was narrowed keeps the wide layout's cells
/// past its right edge, where the owner never sees them. Read whole, a row of Claude's input box carried a
/// stale rule's tail after the pasted line, and the screen rule held every delivery into that pane.
///
/// A cell nothing was written to since an erase reads as a space (V1q, lane-nul 2026-10-18). SwiftTerm 1.18.0
/// keeps it as code 0 and reads it as U+0000 (`CharData.getCharacter`), and Claude Code skips blank cells with
/// cursor moves (`CSI n G`, `CSI n C`): read with SwiftTerm's defaults, a Claude 2.1.303 row held a NUL where
/// the owner sees each space it skipped. AgentSignalsCore's `PaneScreen` turns a NUL into a space as well, so no
/// screen check misread one; without either, the paste rule would not see a message's echo.
///
/// A character that is more than one BMP scalar reads as itself, as the view draws it (V1r, lane-graph
/// 2026-10-18): an emoji outside the BMP (🚀), one with its presentation selector (❤️), a ZWJ sequence, a letter
/// and a combining mark, a CJK character outside the BMP. SwiftTerm 1.18.0 keeps such a character in its
/// terminal's grapheme table, and the cell holds the table's index: `CharData.getCharacter` reads that as a
/// space, `Terminal.getCharacter(for:)` reads the table. Read as a space, an owner's draft of one emoji with the
/// caret clicked before it read as Claude's empty box: a message stood on that look, its echo read as ours with
/// the draft after it, and the Enter sent the draft with the message (live, Claude 2.1.303).
public enum TerminalScreenRows {
  /// Every row of `terminal`'s screen, top first, up to its width: each character as the view draws it, a cell
  /// nothing was written to reads as a space, the cell after a wide character is skipped, and trailing empty
  /// cells are trimmed.
  public static func rows(of terminal: Terminal) -> [String] {
    (0..<terminal.rows).map { row in
      guard let line = terminal.getLine(row: row) else { return "" }
      return line.translateToString(
        trimRight: true, endCol: min(terminal.cols, line.count), skipNullCellsFollowingWide: true,
        characterProvider: { character(of: $0, in: terminal) })
    }
  }

  /// A cell's character: from `terminal`'s grapheme table when the cell holds its index, else the cell's own
  /// scalar; a space for an empty cell (code 0, read as U+0000). SwiftTerm skips a wide character's second cell
  /// by its code, before this runs.
  private static func character(of cell: CharData, in terminal: Terminal) -> Character {
    let character = terminal.getCharacter(for: cell)
    return character == "\u{0}" ? " " : character
  }
}
