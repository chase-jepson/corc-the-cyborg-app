import Foundation

/// A message's echo read from a Claude pane's screen — the rows the owner sees (`PaneScreen`) — not from
/// its byte stream (`PasteEcho`). The stream is not the screen: Claude 2.1.296 draws by cell diff. When a
/// paste makes the input box grow a row, every row of the box is drawn over the old row's cells, and a cell
/// that already held the same character is never sent again. In a pane of 57 to 59 columns the body's
/// placeholder wraps, the "a" of "[Pasted" falls on the "a" of "send_message;", the stream reads
/// "[Psted text #", and the Enter was withheld every time (headed QA 2026-10-11, lane-paste). The screen
/// has no such hole at any width.
///
/// The input box is read as Claude draws it on its alternate screen: a top rule of `─` as wide as the pane
/// (a named session's name sits in it as one label); right under it Claude's plain prompt mark `❯`, one
/// blank, and the text on as many rows as Claude wrapped it to (the caret after the last character: Claude
/// parks the terminal cursor there); a bottom rule of `─` alone; and under it the status line and the
/// footer, which are never read. EVERYTHING between the two rules is read. After the mark, with whitespace
/// and case dropped — the box wraps lines — it must BE the write: the whole line, and for the body Claude's
/// own placeholder `[Pasted text #N +L lines]`. Nothing before it (not
/// even blanks), nothing after it, nothing on a row under it, no second placeholder. The check stands
/// alone: it never leans on the typing rule (b6 ruling).
///
/// - Another mark in the mark's place — `!` (shell mode: an Enter there runs the line in the owner's
///   shell), `#` — is `otherMode`: never ours.
/// - Claude caps the box's height (about half the pane's rows less five): a longer input scrolls and its
///   top leaves the screen. A box that shows only a part of the write is `notWhole` and never counts (b6
///   ruling: never guess from a part).
/// - The box is looked at before write 1a too (`before`): what a box holds that was not seen empty is not
///   the write alone, whatever it shows afterwards — a draft scrolls out of a capped box.
/// - A pane off the alternate screen is not read: its rows may be scrollback.
///
/// Only the message kinds are judged here (`EchoCheck`). Claude 2.1.296 shows no hint in an empty box: the
/// mark and one no-break space.
public enum ScreenEcho {
  /// The input box right before a write. Three facts, never one for two.
  public enum Before: Sendable, Equatable {
    /// One row between the rules, exactly as Claude draws an empty box: the plain prompt mark (and its no-break
    /// space), the caret after them.
    case empty
    /// A box that holds anything else: text, any blank but the mark's own no-break space (a no-break space or
    /// U+1680 typed, a merged cluster in the mark's blank), a second row, another mode's mark, the caret anywhere
    /// but right after the mark.
    case notEmpty
    /// No box on the screen: a dialog, a half-drawn frame, an unknown layout, a pane off the alternate
    /// screen.
    case notSeen
  }

  public enum Reading: Sendable, Equatable {
    /// The box holds this part of the write and nothing else, the caret right after it.
    case ours
    /// The box holds the line alone: the body's placeholder does not show (asked for the whole write).
    case lineOnly
    /// The write shows with other text in the box: a draft or blanks before it, text after or under it, a
    /// second placeholder, a leftover of an earlier write.
    case notOnlyOurs
    /// The box shows only the end of the write: the rest scrolled out of it. With the pane's size.
    case notWhole(columns: Int, rows: Int)
    /// The box is not at Claude's plain prompt: another mark stands in the mark's place (shell mode).
    case otherMode
    /// Claude does not draw on the alternate screen: the rows may be scrollback, and are not read.
    case notAlternate
    /// The screen shows no box with the write in it: a dialog, a half-drawn frame, an unknown layout, an
    /// echo still to come. `Look.unseen` says which check spoke.
    case notShown
  }

  /// Which check found no box with the write in it, when a look reads `notShown` (lane-prec). Only the
  /// record of a held write names it (`ScreenLook`): the withheld Enter's code stays `screenLineMissing` for
  /// each, and its sentence too.
  public enum Unseen: String, Sendable, Equatable, CaseIterable {
    /// Synchronized output is on: the frame is half drawn.
    case redrawing
    /// No box around the cursor's row: the cursor off the screen or on a top rule, no top rule above it, no
    /// bottom rule under it, or a blank first row.
    case noBox
    /// The box's first character is a letter or a digit: no prompt mark stands there.
    case markIsText
    /// The box holds exactly the write, and the caret stands inside it: on a row above the box's last, or
    /// before the end of its last row. A click inside the pasted text moves Claude's caret there. The only
    /// sub-reason with its own words (`WithholdReason.screenCaretInside`, Chase's ruling 2026-10-14); its
    /// code stays `screenLineMissing`.
    case caretInsideText
    /// The box holds exactly the write, and the caret stands past the end of its last row: the column
    /// counts cells and the row's length characters, so a wide character or a trailing blank on that row
    /// reads so.
    case caretPastText
    /// The box holds other text: not the write, not around it, not a part of its end.
    case otherText
  }

  /// What one look read: the reading the guards act on, and for `notShown` which check spoke.
  public struct Look: Sendable, Equatable {
    public let reading: Reading
    /// Nil unless `reading` is `notShown`.
    public let unseen: Unseen?

    public static func shown(_ reading: Reading) -> Look { Look(reading: reading, unseen: nil) }
    public static func unseen(_ why: Unseen) -> Look { Look(reading: .notShown, unseen: why) }
  }

  public enum Part: Sendable, Equatable {
    case line
    /// The line, then the body's placeholder (a write with no body: the line alone).
    case whole
  }

  /// The smallest pane proven to show the whole of any message Corc writes, on live Claude 2.1.296
  /// bytes (lane-paste 2026-10-11): the longest preface the builder makes (a 60-character sender, a 24-digit
  /// id) and its placeholder fit Claude's box at 58x24. The pass's own message fits at 58x22 and 80x18.
  public static let provenColumns = 58
  public static let provenRows = 24

  /// Claude's plain prompt mark.
  static let promptMark: Character = "❯"
  /// The cells Claude's mark and the blank after it take: the caret of an empty box stands right after.
  private static let markCells = 2
  /// The most digits read in a placeholder's number or line count.
  private static let maxPlaceholderDigits = 7
  private static let placeholderStart = Array(PasteEcho.flattened("[Pasted text #"))
  private static let placeholderEnd = Array(PasteEcho.flattened("lines]"))
  static let ruleCharacter: Character = "─"
  /// A rule is a run of at least this many `─`: fewer are text.
  static let minimumRuleCharacters = 8

  /// An empty box's row as Claude draws it, read through `PaneScreen` (trailing spaces trimmed): the mark and its
  /// no-break space, or the mark alone.
  private static let emptyBoxRows: Set<String> = ["\(promptMark)\u{A0}", "\(promptMark)"]

  /// The input box on `screen`, before a write goes into it. `empty` needs positive evidence (V1r, review-graph
  /// SHOULD-1): one row between the rules, that row exactly an empty box's row (`emptyBoxRows`, held raw, never
  /// flattened), the caret right after the mark's two cells. The flattened text drops whitespace, so a draft of
  /// no-break spaces or U+1680 typed read as empty with the caret at its end; and SwiftTerm merges a combining
  /// scalar typed alone (a skin tone, U+20E3) into the no-break space in column 1, a cluster that flattens away
  /// whole — with the caret clicked before it, it read as empty (live, Claude 2.1.303). Anything else is
  /// `notEmpty`: after such a draft is erased, column 1 keeps the merged cluster until Claude redraws the box, and
  /// a write waits until then (fail closed). Not seen: plain spaces, trimmed with the row (spaces alone, the caret
  /// clicked before them, read as empty), and a draft Claude draws nothing for (a zero-width space, a lone
  /// combining mark).
  public static func before(on screen: PaneScreen) -> Before {
    guard screen.isAlternateScreen, !screen.isRedrawing, let box = inputBox(on: screen) else { return .notSeen }
    // The box is found around the cursor's row, so with one row the cursor stands on it.
    let isEmpty = box.rowCount == 1 && screen.cursorColumn == markCells
      && emptyBoxRows.contains(screen.rows[screen.cursorRow])
    return isEmpty ? .empty : .notEmpty
  }

  /// What `screen` shows of `part` of the write.
  /// - Parameter takesTextBefore: the write is sent with whatever the owner left in the box before it
  ///   (Deliver Now, PF9). Text after or under it never counts.
  public static func read(
    _ part: Part, of injection: PromptInjection, on screen: PaneScreen, takesTextBefore: Bool
  ) -> Reading {
    look(part, of: injection, on: screen, takesTextBefore: takesTextBefore).reading
  }

  /// `read`, with the check that spoke when the screen shows no write (`Unseen`).
  public static func look(
    _ part: Part, of injection: PromptInjection, on screen: PaneScreen, takesTextBefore: Bool
  ) -> Look {
    guard screen.isAlternateScreen else { return .shown(.notAlternate) }
    guard !screen.isRedrawing else { return .unseen(.redrawing) }
    guard let box = inputBox(on: screen) else { return .unseen(.noBox) }
    guard box.mark == promptMark else {
      return box.mark.isLetter || box.mark.isNumber ? .unseen(.markIsText) : .shown(.otherMode)
    }
    let ours = Ours(line: PasteEcho.flattened(injection.line.text), marker: PasteEcho.flattened(injection.line.marker))
    guard part == .whole, injection.body != nil else {
      return reading(of: box, expecting: ours.line, of: ours, takesTextBefore: takesTextBefore)
    }
    guard let placeholder = placeholder(endingAt: Array(box.text)) else {
      // No placeholder ends the box: the body does not show there.
      let lineAlone = reading(of: box, expecting: ours.line, of: ours, takesTextBefore: takesTextBefore)
      return lineAlone.reading == .ours ? .shown(.lineOnly) : lineAlone
    }
    return reading(of: box, expecting: ours.line + String(placeholder), of: ours, takesTextBefore: takesTextBefore)
  }

  /// The write's own text, whitespace and case dropped.
  private struct Ours {
    let line: String
    let marker: String
  }

  /// `expected` is the write's line, or the line and the one placeholder that ends the box.
  private static func reading(
    of box: InputBox, expecting expected: String, of ours: Ours, takesTextBefore: Bool
  ) -> Look {
    if box.text == expected {
      guard box.isCaretAtEnd else { return .unseen(box.isCaretPastEnd ? .caretPastText : .caretInsideText) }
      // Blanks or a line break between the mark and the write are the owner's.
      return .shown(box.startsRightAfterTheMark || takesTextBefore ? .ours : .notOnlyOurs)
    }
    if box.text.hasSuffix(expected) { return .shown(takesTextBefore && box.isCaretAtEnd ? .ours : .notOnlyOurs) }
    // The line with anything else around it: text after or under it, a second placeholder.
    if box.text.contains(ours.line) { return .shown(.notOnlyOurs) }
    // The end of the write with its marker: the rest scrolled out. A placeholder alone is anyone's.
    if expected.hasSuffix(box.text), box.text.contains(ours.marker) {
      return .shown(.notWhole(columns: box.columns, rows: box.screenRows))
    }
    return .unseen(.otherText)
  }

  /// Claude's input box on a screen: every row between its two rules.
  private struct InputBox {
    /// The first character of the box's first row: the prompt mark, when the box is Claude's.
    let mark: Character
    /// What the box holds after the mark, whitespace and case dropped.
    let text: String
    let rowCount: Int
    /// The text starts on the first row, one blank after the mark.
    let startsRightAfterTheMark: Bool
    /// The caret is on the box's last row, right after its last character.
    let isCaretAtEnd: Bool
    /// The caret is on the box's last row, past its last character.
    let isCaretPastEnd: Bool
    /// The pane's size: the top rule spans its width.
    let columns: Int
    let screenRows: Int
  }

  /// The box the cursor is in: the rows between the nearest top rule above the cursor's row and the nearest
  /// bottom rule below it. Nil for any other layout, and for a box whose first row is blank.
  private static func inputBox(on screen: PaneScreen) -> InputBox? {
    let rows = screen.rows
    guard let rules = rules(around: screen), let top = rules.top, let bottom = rules.bottom else { return nil }
    let held = rows[(top + 1)..<bottom].map(PasteEcho.flattened)
    guard let mark = held.first?.first else { return nil }
    let afterMark = rows[top + 1].drop { $0.isWhitespace }.dropFirst()
    let caretRow = rows[screen.cursorRow]
    return InputBox(
      mark: mark, text: String(held.joined().dropFirst()), rowCount: held.count,
      startsRightAfterTheMark: afterMark.prefix { $0.isWhitespace }.count == 1 && held[0].count > 1
        && rows[top + 1].first == mark,
      // A blank row's caret stands after the two cells of the mark or of a wrapped row's indent.
      isCaretAtEnd: screen.cursorRow == bottom - 1 && screen.cursorColumn == max(caretRow.count, markCells),
      isCaretPastEnd: screen.cursorRow == bottom - 1 && screen.cursorColumn > max(caretRow.count, markCells),
      columns: rows[top].count, screenRows: rows.count)
  }

  /// The box a look found, in geometry and flags only — never its text — for the record of a held write
  /// (`ScreenLook`). The flags hold the box's text after the mark, and the whole screen's, with whitespace
  /// and case dropped, against the write's line and marker.
  public struct BoxFacts: Sendable, Equatable {
    /// The nearest top rule above the cursor's row and bottom rule under it; nil each when there is none,
    /// both when the cursor is off the screen or on a top rule.
    public let topRuleRow: Int?
    public let bottomRuleRow: Int?
    /// Rows between the two rules; nil when there is no box.
    public let rowCount: Int?
    /// Characters on the cursor's row, trailing blanks trimmed: what the caret's column is held against.
    public let caretRowLength: Int?
    public let isLine: Bool
    public let hasLine: Bool
    public let hasMarker: Bool
    public let endsInPlaceholder: Bool
    /// The line shows somewhere on the screen, in the box or not.
    public let screenHasLine: Bool

    public init(
      topRuleRow: Int?, bottomRuleRow: Int?, rowCount: Int?, caretRowLength: Int?, isLine: Bool, hasLine: Bool,
      hasMarker: Bool, endsInPlaceholder: Bool, screenHasLine: Bool
    ) {
      self.topRuleRow = topRuleRow
      self.bottomRuleRow = bottomRuleRow
      self.rowCount = rowCount
      self.caretRowLength = caretRowLength
      self.isLine = isLine
      self.hasLine = hasLine
      self.hasMarker = hasMarker
      self.endsInPlaceholder = endsInPlaceholder
      self.screenHasLine = screenHasLine
    }
  }

  public static func boxFacts(of injection: PromptInjection, on screen: PaneScreen) -> BoxFacts {
    let rules = rules(around: screen)
    let line = PasteEcho.flattened(injection.line.text)
    let caretRowLength = screen.rows.indices.contains(screen.cursorRow) ? screen.rows[screen.cursorRow].count : nil
    let screenHasLine = showsLine(of: injection, on: screen)
    guard let box = inputBox(on: screen) else {
      return BoxFacts(
        topRuleRow: rules?.top, bottomRuleRow: rules?.bottom, rowCount: nil, caretRowLength: caretRowLength,
        isLine: false, hasLine: false, hasMarker: false, endsInPlaceholder: false, screenHasLine: screenHasLine)
    }
    return BoxFacts(
      topRuleRow: rules?.top, bottomRuleRow: rules?.bottom, rowCount: box.rowCount, caretRowLength: caretRowLength,
      isLine: box.text == line, hasLine: box.text.contains(line),
      hasMarker: box.text.contains(PasteEcho.flattened(injection.line.marker)),
      endsInPlaceholder: placeholder(endingAt: Array(box.text)) != nil, screenHasLine: screenHasLine)
  }

  /// The write's line shows somewhere on `screen`, whitespace and case dropped: in the box or not.
  static func showsLine(of injection: PromptInjection, on screen: PaneScreen) -> Bool {
    PasteEcho.flattened(screen.rows.joined()).contains(PasteEcho.flattened(injection.line.text))
  }

  /// The rule rows around the cursor's row: the nearest top rule above it, the nearest bottom rule under it
  /// (nil each when there is none). Nil for a cursor off the screen or on a top rule.
  private static func rules(around screen: PaneScreen) -> (top: Int?, bottom: Int?)? {
    let rows = screen.rows
    guard rows.indices.contains(screen.cursorRow), !isTopRule(rows[screen.cursorRow]) else { return nil }
    return (
      rows[..<screen.cursorRow].lastIndex(where: isTopRule), rows[(screen.cursorRow + 1)...].firstIndex(where: isBottomRule)
    )
  }

  /// The box's bottom rule: `─` alone.
  static func isBottomRule(_ row: String) -> Bool {
    row.count >= minimumRuleCharacters && row.allSatisfy { $0 == ruleCharacter }
  }

  /// The box's top rule: a run of `─` from the row's start, ending in `─`; one label may sit in it (a named
  /// session's name, `──────── night-shift ─`).
  static func isTopRule(_ row: String) -> Bool {
    let lead = row.prefix { $0 == ruleCharacter }
    guard lead.count >= minimumRuleCharacters, row.last == ruleCharacter else { return false }
    let afterLabel = row.dropFirst(lead.count).drop { $0 != ruleCharacter }
    return afterLabel.allSatisfy { $0 == ruleCharacter }
  }

  /// `[pastedtext#N+Llines]` at the very end of `shown` (flattened), or nil. L is not tied to the body's
  /// line count: one body shape is captured live (b6 ruling: left out until more are).
  private static func placeholder(endingAt shown: [Character]) -> [Character]? {
    var index = shown.count
    guard take(placeholderEnd, before: &index, in: shown), takeDigits(before: &index, in: shown),
      take(["+"], before: &index, in: shown), takeDigits(before: &index, in: shown),
      take(placeholderStart, before: &index, in: shown)
    else { return nil }
    return Array(shown[index...])
  }

  private static func take(_ word: [Character], before index: inout Int, in shown: [Character]) -> Bool {
    guard index >= word.count, Array(shown[(index - word.count)..<index]) == word else { return false }
    index -= word.count
    return true
  }

  private static func takeDigits(before index: inout Int, in shown: [Character]) -> Bool {
    var count = 0
    while index > 0, count < maxPlaceholderDigits, shown[index - 1].isASCII, shown[index - 1].isNumber {
      index -= 1
      count += 1
    }
    return count > 0
  }
}
