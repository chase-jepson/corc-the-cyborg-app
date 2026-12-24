import Foundation

/// One block of a run's report as the window shows it (QA pass 3 B4). Text is inline Markdown already
/// parsed and cleaned by `PlaybookReportText.attributed` (only `https` links, nothing hidden); code is
/// verbatim.
public enum PlaybookReportBlock: Equatable, Sendable {
  /// `#` to `######`.
  case heading(level: Int, text: AttributedString)
  case paragraph(AttributedString)
  /// One list item: its marker as shown ("•" or "3."), how deep it is nested (0 at the top), its text.
  case listItem(marker: String, depth: Int, text: AttributedString)
  case quote(AttributedString)
  /// A fenced code block or a table, verbatim, for a fixed-width font.
  case code(String)
  /// `---`, `***` or `___`.
  case rule
}

/// Reads a cleaned report into blocks, leniently: an agent writes what it likes, so any text reads as
/// some block and nothing is an error. Each text goes through `PlaybookReportText.attributed`, so
/// links are filtered and character references are cleaned after parsing, as for the whole report
/// before. It hides nothing: the findings block is taken out of the raw report before
/// (`PlaybookReportText.shown`).
enum PlaybookReportReader {
  /// At most `PlaybookReportText.maximumBlocks` blocks of at most `maximumBlockLines` lines; `isCut`
  /// when a block or a line was left out (the reading stops there).
  static func blocks(_ text: String) -> (blocks: [PlaybookReportBlock], isCut: Bool) {
    var reader = Reader(lines: text.split(separator: "\n", omittingEmptySubsequences: false))
    return reader.read()
  }

  /// List items nest at most this deep; deeper ones show at this depth.
  static let maximumDepth = 4
}

private struct Reader {
  let lines: [Substring]
  private var index = 0
  private var blocks: [PlaybookReportBlock] = []
  private var paragraph: [String] = []
  /// A block or a block's line was left out; the reading stops.
  private var isCut = false

  init(lines: [Substring]) {
    self.lines = lines
  }

  mutating func read() -> (blocks: [PlaybookReportBlock], isCut: Bool) {
    while index < lines.count, !isCut {
      let line = lines[index]
      if line.allSatisfy(\.isWhitespace) {
        endParagraph()
        index += 1
      } else if let fence = Fence(line) {
        endParagraph()
        readFence(fence)
      } else if Self.startsBlock(line) {
        endParagraph()
        readBlock(line)
      } else {
        paragraph.append(line.trimmingCharacters(in: .whitespaces))
        index += 1
      }
    }
    endParagraph()
    return (blocks, isCut)
  }

  // MARK: Blocks

  /// Adds a block while there is room (review-pbfix MED-1: every block is a view in the window); the
  /// first one past `maximumBlocks` ends the reading, unparsed.
  private mutating func add(_ block: @autoclosure () -> PlaybookReportBlock) {
    guard blocks.count < PlaybookReportText.maximumBlocks else {
      isCut = true
      return
    }
    blocks.append(block())
  }

  /// A block's first `maximumBlockLines` lines (review-pbfix round 2 LOW-C); more cut the report.
  private mutating func capped(_ lines: [String]) -> [String] {
    guard lines.count > PlaybookReportText.maximumBlockLines else { return lines }
    isCut = true
    return Array(lines.prefix(PlaybookReportText.maximumBlockLines))
  }

  private mutating func endParagraph() {
    guard !paragraph.isEmpty else { return }
    let text = capped(paragraph).joined(separator: "\n")
    paragraph = []
    add(.paragraph(PlaybookReportText.attributed(text)))
  }

  /// A heading, rule, list item, quote or table starting at `line`.
  private mutating func readBlock(_ line: Substring) {
    if let (level, text) = Self.heading(line) {
      add(.heading(level: level, text: PlaybookReportText.attributed(text)))
      index += 1
    } else if Self.isRule(line) {
      add(.rule)
      index += 1
    } else if let item = ListItem(line) {
      index += 1
      // Continuation lines: the text that follows until a blank line or the next block.
      var parts = [item.text]
      while index < lines.count, !lines[index].allSatisfy(\.isWhitespace), !Self.startsBlock(lines[index]),
        Fence(lines[index]) == nil
      {
        parts.append(lines[index].trimmingCharacters(in: .whitespaces))
        index += 1
      }
      let text = capped(parts).joined(separator: "\n")
      add(.listItem(marker: item.marker, depth: item.depth, text: PlaybookReportText.attributed(text)))
    } else if Self.quoteText(line) != nil {
      var parts: [String] = []
      while index < lines.count, let text = Self.quoteText(lines[index]) {
        parts.append(text)
        index += 1
      }
      let text = capped(parts).joined(separator: "\n")
      add(.quote(PlaybookReportText.attributed(text)))
    } else {
      var rows: [String] = []
      while index < lines.count, Self.isTableRow(lines[index]) {
        rows.append(lines[index].trimmingCharacters(in: .whitespaces))
        index += 1
      }
      let table = capped(rows).joined(separator: "\n")
      add(.code(PlaybookAgentText.block(table)))
    }
  }

  private mutating func readFence(_ fence: Fence) {
    let body = index + 1
    var close = body
    while close < lines.count, !fence.isClosed(by: lines[close]) { close += 1 }
    index = close < lines.count ? close + 1 : lines.count
    let code = capped(lines[body..<min(close, lines.count)].map(String.init)).joined(separator: "\n")
    add(.code(PlaybookAgentText.block(code)))
  }

  // MARK: Line kinds

  private static func startsBlock(_ line: Substring) -> Bool {
    heading(line) != nil || isRule(line) || ListItem(line) != nil || quoteText(line) != nil || isTableRow(line)
  }

  /// Up to three spaces, one to six `#`, then a space or the end; a closing run of `#` is dropped.
  static func heading(_ line: Substring) -> (Int, String)? {
    guard let rest = indented(line) else { return nil }
    let level = rest.prefix { $0 == "#" }.count
    let after = rest.dropFirst(level)
    guard (1...6).contains(level), after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
    var text = after.trimmingCharacters(in: .whitespaces)
    let closing = text.reversed().prefix { $0 == "#" }.count
    if closing > 0, text.count == closing || text.dropLast(closing).last == " " {
      text = String(text.dropLast(closing)).trimmingCharacters(in: .whitespaces)
    }
    return text.isEmpty ? nil : (level, text)
  }

  /// Three or more `-`, `*` or `_`, all the same, spaces allowed between.
  static func isRule(_ line: Substring) -> Bool {
    guard let rest = indented(line) else { return false }
    let marks = rest.filter { $0 != " " && $0 != "\t" }
    guard marks.count >= 3, let mark = marks.first, "-*_".contains(mark) else { return false }
    return marks.allSatisfy { $0 == mark }
  }

  /// `>` then the quoted text (one space after `>` dropped).
  static func quoteText(_ line: Substring) -> String? {
    guard let rest = indented(line), rest.first == ">" else { return nil }
    let text = rest.dropFirst()
    return String(text.first == " " ? text.dropFirst() : text)
  }

  static func isTableRow(_ line: Substring) -> Bool {
    line.trimmingCharacters(in: .whitespaces).first == "|"
  }

  /// The line after up to three spaces of indent; nil when it is indented more.
  private static func indented(_ line: Substring) -> Substring? {
    let spaces = line.prefix { $0 == " " }.count
    return spaces <= 3 ? line.dropFirst(spaces) : nil
  }
}

/// A `- `, `* `, `+ ` or `1. ` / `1) ` list item, any indent (two spaces a level).
private struct ListItem {
  let marker: String
  let depth: Int
  let text: String

  init?(_ line: Substring) {
    let indent = line.prefix { $0 == " " || $0 == "\t" }
    let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    let rest = line.dropFirst(indent.count)
    if let bullet = rest.first, "-*+".contains(bullet), rest.dropFirst().first == " " {
      marker = "•"
      text = String(rest.dropFirst(2))
    } else {
      let digits = rest.prefix { $0.isASCII && $0.isNumber }
      let after = rest.dropFirst(digits.count)
      guard (1...9).contains(digits.count), let mark = after.first, mark == "." || mark == ")",
        after.dropFirst().first == " "
      else { return nil }
      marker = "\(digits)."
      text = String(after.dropFirst(2))
    }
    depth = min(width / 2, PlaybookReportReader.maximumDepth)
  }
}

/// An opening code fence: three or more backticks or tildes, then an info string (with no backtick
/// after backticks: such a line is inline code, CommonMark).
private struct Fence: Equatable {
  let mark: Character
  let length: Int

  init?(_ line: Substring) {
    let spaces = line.prefix { $0 == " " }.count
    guard spaces <= 3 else { return nil }
    let rest = line.dropFirst(spaces)
    guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
    let length = rest.prefix { $0 == mark }.count
    guard length >= 3, mark == "~" || !rest.dropFirst(length).contains("`") else { return nil }
    self.mark = mark
    self.length = length
  }

  func isClosed(by line: Substring) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.count >= length && trimmed.allSatisfy { $0 == mark }
  }
}
