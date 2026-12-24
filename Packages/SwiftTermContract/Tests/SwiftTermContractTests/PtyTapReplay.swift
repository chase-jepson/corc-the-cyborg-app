@testable import AgentSignalsCore
import AppKit
import Foundation
import SwiftTerm
import TerminalTheming

/// lane-prec: replays a Debug PTY tap (`PtyTap`) into a real SwiftTerm `TerminalView` and reads it the way
/// the App reads a pane (`TerminalViewStore.screen(of:)`: `TerminalScreenRows`), at one look of the paste
/// rule: the frames the view had taken then, in the order it took them, with its resizes. It reports the
/// box rows — each with its stored length against the terminal's width, and any old cells past the edge —,
/// each box cell's character and SGR attributes, the line CommandOS pasted, and the first place where the
/// box's text, exactly as the screen rule reads it, parts from the line. `Scripts/replay-pty-tap.sh <tap>
/// [look record n]` runs it on a live tap.
@MainActor
struct PtyTapReplay {
  struct Cell: Equatable {
    let row: Int
    let column: Int
    let character: Character
    let style: CharacterStyle
    let foreground: Attribute.Color
    let background: Attribute.Color

    /// `'A'` and, when not plain, its attributes: `'A'[dim inverse fg=ansi(8)]`.
    var described: String {
      var marks: [String] = []
      let named: [(CharacterStyle, String)] = [
        (.bold, "bold"), (.dim, "dim"), (.italic, "italic"), (.underline, "underline"), (.blink, "blink"),
        (.inverse, "inverse"), (.invisible, "invisible"), (.crossedOut, "crossed"),
      ]
      marks += named.filter { style.contains($0.0) }.map(\.1)
      // Either default stands for the terminal's own colour: a written cell's background is `defaultColor`,
      // a blank one's `defaultInvertedColor`.
      if !Self.isDefault(foreground) { marks.append("fg=\(Self.color(foreground))") }
      if !Self.isDefault(background) { marks.append("bg=\(Self.color(background))") }
      let scalars = character.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: "+")
      return "'\(character)'(\(scalars))" + (marks.isEmpty ? "" : "[\(marks.joined(separator: " "))]")
    }

    static func isDefault(_ color: Attribute.Color) -> Bool {
      color == .defaultColor || color == .defaultInvertedColor
    }

    static func color(_ color: Attribute.Color) -> String {
      switch color {
      case .ansi256(let code): "ansi(\(code))"
      case .trueColor(let red, let green, let blue): "rgb(\(red),\(green),\(blue))"
      case .defaultColor: "default"
      case .defaultInvertedColor: "defaultInverted"
      }
    }
  }

  struct Report {
    /// The look replayed: its record, and how many frames the view had taken then.
    let look: PtyTapRecord
    let framesFed: Int
    let screen: PaneScreen
    /// What the screen rule reads on the replay (the line's part).
    let replayed: ScreenEcho.Look?
    /// The line CommandOS pasted before the look (from the tap's `automation` source).
    let line: String?
    let boxRows: ClosedRange<Int>?
    /// The box's cells up to the width, the prompt mark and blanks left out.
    let cells: [Cell]
    /// Each box row's stored length (SwiftTerm keeps a narrowed row's old cells) and what those old cells
    /// past the width hold, trimmed.
    let stored: [Int: (length: Int, pastTheEdge: String)]
    let columns: Int
    /// Where the box's text as read stops being the line; nil when it is the line (or there is no line).
    let firstDifference: String?
    let text: String
  }

  enum Problem: Error, CustomStringConvertible {
    case noLook
    case noSize

    var description: String {
      switch self {
      case .noLook: "the tap has no look of the paste rule"
      case .noSize: "the tap has no view size (no meta, size or look record)"
      }
    }
  }

  let records: [PtyTapRecord]

  /// The look a replay stops at by default: the last look of a wait before the tap's first hold, else its
  /// last look.
  func defaultLook() -> PtyTapRecord? {
    let looks = records.filter { $0.t == "look" && $0.phase == "wait" }
    guard let hold = records.first(where: { $0.t == "hold" }) else { return looks.last }
    return looks.last { $0.n < hold.n } ?? looks.last
  }

  /// Replays the tap up to `look` (default: `defaultLook()`).
  func replay(at lookNumber: UInt64? = nil) throws -> Report {
    let sorted = records.sorted { $0.n < $1.n }
    guard let look = lookNumber.flatMap({ number in sorted.first { $0.n == number } }) ?? defaultLook() else {
      throw Problem.noLook
    }
    guard let start = sorted.first(where: { $0.t == "meta" || $0.t == "size" }) ?? (look.cols != nil ? look : nil),
      let columns = start.cols, let rows = start.rows
    else { throw Problem.noSize }
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.resize(cols: columns, rows: rows)
    var frames: [UInt64: Data] = [:]
    for record in sorted where record.t == "out" {
      if let seq = record.seq, let bytes = record.bytes { frames[seq] = bytes }
    }
    // The view's own history: its feeds and resizes in the order they happened, up to the look.
    let limit = look.framesFed.map(Int.init)
    var fed = 0
    for record in sorted where record.n < look.n {
      if let limit, fed >= limit { break }
      switch record.t {
      case "fed":
        if let seq = record.seq, let bytes = frames[seq] { view.feed(byteArray: ArraySlice([UInt8](bytes))) }
        fed += 1
      case "size":
        if let cols = record.cols, let rows = record.rows { view.resize(cols: cols, rows: rows) }
      default:
        break
      }
    }
    let screen = Self.screen(of: view)
    let line = Self.pastedLine(before: look, in: sorted)
    let replayed = line.flatMap(Self.injection).map {
      ScreenEcho.look(.line, of: $0, on: screen, takesTextBefore: false)
    }
    let terminal = view.getTerminal()
    let box = Self.box(of: screen)
    let cells = box.map { Self.cells(of: terminal, rows: $0) } ?? []
    let stored = box.map { Self.stored(terminal, rows: $0) } ?? [:]
    let difference = line.flatMap { line in
      box.flatMap { Self.firstDifference(in: screen, box: $0, from: line, cells: cells) }
    }
    let report = Report(
      look: look, framesFed: fed, screen: screen, replayed: replayed, line: line, boxRows: box, cells: cells,
      stored: stored, columns: terminal.cols, firstDifference: difference, text: "")
    return Report(
      look: look, framesFed: fed, screen: screen, replayed: replayed, line: line, boxRows: box, cells: cells,
      stored: stored, columns: terminal.cols, firstDifference: difference, text: Self.describe(report))
  }

  /// Each of `rows`' stored length, and the text of its cells past the terminal's width.
  static func stored(_ terminal: Terminal, rows: ClosedRange<Int>) -> [Int: (length: Int, pastTheEdge: String)] {
    var stored: [Int: (length: Int, pastTheEdge: String)] = [:]
    for row in rows {
      guard let line = terminal.getLine(row: row) else { continue }
      let past =
        line.count > terminal.cols
        ? line.translateToString(trimRight: true, startCol: terminal.cols, skipNullCellsFollowingWide: true) : ""
      stored[row] = (line.count, past.replacingOccurrences(of: "\u{0}", with: " ").trimmingCharacters(in: .whitespaces))
    }
    return stored
  }

  /// The rows, the cursor and the flags, read as `TerminalViewStore.screen(of:)` reads them.
  static func screen(of view: TerminalView) -> PaneScreen {
    let terminal = view.getTerminal()
    let rows = TerminalScreenRows.rows(of: terminal)
    let cursor = terminal.getCursorLocation()
    return PaneScreen(
      rows: rows, cursorRow: cursor.y, cursorColumn: cursor.x, isCursorVisible: true,
      isAlternateScreen: terminal.isCurrentBufferAlternate, isRedrawing: terminal.synchronizedOutputActive)
  }

  /// The text of the last automation paste before `look` that is one line (write 1a), paste marks off.
  static func pastedLine(before look: PtyTapRecord, in records: [PtyTapRecord]) -> String? {
    let start = "\u{1B}[200~"
    let end = "\u{1B}[201~"
    return records.filter { $0.n < look.n && $0.t == "src" && $0.source == "automation" }
      .compactMap { $0.bytes.map { String(decoding: $0, as: UTF8.self) } }
      .filter { $0.hasPrefix(start) && $0.hasSuffix(end) }
      .map { String($0.dropFirst(start.count).dropLast(end.count)) }
      .last { !$0.contains("\n") }
  }

  /// A one-line write of `line`, its marker the message id (`CommandOS message <id> from …`).
  static func injection(_ line: String) -> PromptInjection? {
    let words = line.split(separator: " ")
    guard words.count > 2, words[0] == "CommandOS", words[1] == "message",
      let made = try? PromptLine.replaying(line, marker: String(words[2])).get()
    else { return nil }
    return PromptInjection(line: made)
  }

  /// The rows between the nearest top rule above the cursor and the nearest bottom rule under it.
  static func box(of screen: PaneScreen) -> ClosedRange<Int>? {
    func isRule(_ row: String) -> Bool { row.hasPrefix("────────") && row.hasSuffix("─") }
    let rows = screen.rows
    guard rows.indices.contains(screen.cursorRow),
      let top = rows[..<screen.cursorRow].lastIndex(where: isRule),
      let bottom = rows[(screen.cursorRow + 1)...].firstIndex(where: isRule), top + 1 <= bottom - 1
    else { return nil }
    return (top + 1)...(bottom - 1)
  }

  /// Every cell of `rows` that holds a character: the prompt mark, blanks and the halves of wide
  /// characters left out.
  static func cells(of terminal: Terminal, rows: ClosedRange<Int>) -> [Cell] {
    var cells: [Cell] = []
    for row in rows {
      guard let line = terminal.getLine(row: row) else { continue }
      for column in 0..<min(line.count, terminal.cols) {
        let data = line[column]
        guard data.width > 0 else { continue }
        let character = terminal.getCharacter(for: data)
        if character.isWhitespace || character == "\u{0}" || character == "❯" { continue }
        cells.append(
          Cell(
            row: row, column: column, character: character, style: data.attribute.style,
            foreground: data.attribute.fg, background: data.attribute.bg))
      }
    }
    return cells
  }

  /// Where the box's text — `screen`'s rows, exactly what the screen rule reads, whitespace and case dropped,
  /// the prompt mark left out — stops being `line`'s; nil when it is the line and nothing more. A place is
  /// the row and the column within the row's text (a cell's column, but for wide characters), with the
  /// cell's attributes when it lies inside the width.
  static func firstDifference(in screen: PaneScreen, box: ClosedRange<Int>, from line: String, cells: [Cell]) -> String? {
    var read: [(row: Int, column: Int, character: Character)] = []
    for row in box {
      for (column, character) in screen.rows[row].enumerated() where !character.isWhitespace {
        read.append((row, column, character))
      }
    }
    if !read.isEmpty { read.removeFirst() }  // the prompt mark: the rule reads the text after it
    func shown(_ place: (row: Int, column: Int, character: Character)) -> String {
      cells.first { $0.row == place.row && $0.column == place.column && $0.character == place.character }?.described
        ?? "'\(place.character)'"
    }
    let expected = Array(line.filter { !$0.isWhitespace })
    for (index, want) in expected.enumerated() {
      guard index < read.count else {
        return "the box's text ends after \(index) of the line's \(expected.count) characters; next expected '\(want)'"
      }
      let place = read[index]
      if place.character.lowercased() != want.lowercased() {
        return "character \(index) of the line, row \(place.row) column \(place.column): got \(shown(place)), expected '\(want)'"
      }
    }
    guard read.count > expected.count else { return nil }
    let more = read[expected.count]
    return "the whole line, then more at row \(more.row) column \(more.column): \(shown(more)) "
      + "(\(read.count - expected.count) characters after the line)"
  }

  static func describe(_ report: Report) -> String {
    var text: [String] = []
    let look = report.look
    text.append(
      "look n=\(look.n) phase=\(look.phase ?? "?") part=\(look.part ?? "?") reading=\(look.reading ?? "?")"
        + (look.unseen.map { "/\($0)" } ?? "") + " framesFed=\(look.framesFed.map(String.init) ?? "?")")
    let screen = report.screen
    text.append(
      "replay: fed \(report.framesFed) frames; cursor (\(screen.cursorRow), \(screen.cursorColumn)); "
        + "alt=\(screen.isAlternateScreen) redrawing=\(screen.isRedrawing)")
    if let replayed = report.replayed {
      text.append(
        "ScreenEcho on the replay (line): \(ScreenLookWords.reading(replayed.reading))"
          + (replayed.unseen.map { "/\($0.rawValue)" } ?? ""))
    }
    text.append("expected line: \(report.line ?? "(no automation paste before the look)")")
    if let box = report.boxRows {
      text.append("box rows \(box.lowerBound)...\(box.upperBound):")
      for row in box {
        text.append(String(format: "  %02d|%@|", row, screen.rows[row]))
        if let stored = report.stored[row] {
          text.append(
            "     stored \(stored.length) cells, width \(report.columns)"
              + (stored.pastTheEdge.isEmpty ? "" : "; past the edge (not read): \(stored.pastTheEdge)"))
        }
        let cells = report.cells.filter { $0.row == row }.map { "\($0.column):\($0.described)" }
        text.append("     " + cells.joined(separator: " "))
      }
    } else {
      text.append("no box around the cursor")
    }
    text.append("first difference: \(report.firstDifference ?? "none — the box holds the line")")
    return text.joined(separator: "\n")
  }
}

/// The reading's name, as the record writes it.
enum ScreenLookWords {
  static func reading(_ reading: ScreenEcho.Reading) -> String {
    switch reading {
    case .ours: "ours"
    case .lineOnly: "lineOnly"
    case .notOnlyOurs: "notOnlyOurs"
    case .notWhole: "notWhole"
    case .otherMode: "otherMode"
    case .notAlternate: "notAlternate"
    case .notShown: "notShown"
    }
  }
}
