import Foundation

/// Why a topic did not parse, and on which line (1-based).
public struct HelpParseError: Error, Equatable, CustomStringConvertible {
  public enum Problem: Equatable, Sendable {
    case missingTitle
    case secondTitle
    case trailingWhitespace
    case tab
    /// A construct outside the supported subset, named.
    case unsupported(String)
    case tableColumns(expected: Int, found: Int)
    case unterminatedCodeBlock
    /// A list, table, callout or code block that follows text without a blank line.
    case missingBlankLine
    case numberedListOrder(expected: Int, found: Int)
    case inline(String)
  }

  public let line: Int
  public let problem: Problem

  public init(line: Int, problem: Problem) {
    self.line = line
    self.problem = problem
  }

  public var description: String { "line \(line): \(problem)" }
}

extension HelpParseError.Problem: CustomStringConvertible {
  public var description: String {
    switch self {
    case .missingTitle: "the file must start with a # title"
    case .secondTitle: "a second # title (use ## for sections)"
    case .trailingWhitespace: "trailing whitespace"
    case .tab: "a tab character"
    case .unsupported(let construct): "unsupported Markdown: \(construct)"
    case .tableColumns(let expected, let found): "a table row with \(found) cells instead of \(expected)"
    case .unterminatedCodeBlock: "a code block without its closing ```"
    case .missingBlankLine: "a block that needs a blank line before it"
    case .numberedListOrder(let expected, let found): "numbered item \(found) where \(expected) belongs"
    case .inline(let reason): "inline Markdown did not parse: \(reason)"
    }
  }
}

/// A strict reader for the Markdown subset Help topics use:
///
/// - one `# Title` on the first line, then `##` / `###` headings;
/// - paragraphs (lines joined with a space);
/// - `- ` bullet lists and `1. ` numbered lists (counting from 1), no nesting, continuation lines
///   indented;
/// - tables with a `|---|` separator row and the same cell count on every row;
/// - fenced code blocks (```` ``` ````);
/// - `> ` block quotes, drawn as callouts;
/// - inline bold, italic, `code` and links (Foundation's inline Markdown).
///
/// Anything else — deeper headings, `*` bullets, HTML, images, rules, indented code, hard breaks,
/// tabs, trailing whitespace — is an error, so a topic cannot ship a construct the window would
/// show as raw text.
public enum HelpMarkdownParser {
  public static func parse(_ markdown: String) throws -> HelpDocument {
    var reader = LineReader(markdown)
    try reader.checkWhitespace()
    let title = try reader.readTitle()
    var blocks: [HelpBlock] = []
    while let line = reader.peek() {
      if line.text.isEmpty {
        reader.advance()
        continue
      }
      blocks.append(try reader.readBlock())
    }
    return HelpDocument(title: title, blocks: blocks)
  }
}

private struct Line {
  let number: Int
  let text: String
}

private struct LineReader {
  private let lines: [Line]
  private var index = 0

  /// Lines split at any line ending (`\n`, `\r\n`, `\r`), after a leading byte-order mark.
  init(_ markdown: String) {
    var texts = markdown.droppingByteOrderMark
      .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map(String.init)
    if texts.last == "" { texts.removeLast() }
    lines = texts.enumerated().map { Line(number: $0.offset + 1, text: $0.element) }
  }

  func peek() -> Line? { index < lines.count ? lines[index] : nil }
  mutating func advance() { index += 1 }

  func checkWhitespace() throws {
    for line in lines {
      if line.text.contains("\t") { throw HelpParseError(line: line.number, problem: .tab) }
      if line.text.last?.isWhitespace == true {
        throw HelpParseError(line: line.number, problem: .trailingWhitespace)
      }
    }
  }

  mutating func readTitle() throws -> String {
    guard let first = peek(), first.text.hasPrefix("# ") else {
      throw HelpParseError(line: 1, problem: .missingTitle)
    }
    let title = first.text.dropFirst(2).trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { throw HelpParseError(line: 1, problem: .missingTitle) }
    advance()
    if let next = peek(), !next.text.isEmpty {
      throw HelpParseError(line: next.number, problem: .missingBlankLine)
    }
    return title
  }

  /// Reads the block starting at the current (non-blank) line.
  mutating func readBlock() throws -> HelpBlock {
    guard let line = peek() else { preconditionFailure("readBlock past the end") }
    let text = line.text
    if text.hasPrefix("```") { return try readCode() }
    if text.hasPrefix("#") { return try readHeading() }
    if text.hasPrefix("|") { return try readTable() }
    if text.hasPrefix(">") { return try readCallout() }
    if text.hasPrefix("- ") { return .bulletList(try readList(numbered: false)) }
    if Self.numberMarker(text) != nil { return .numberedList(try readList(numbered: true)) }
    if let construct = Self.unsupportedBlockStart(text) {
      throw HelpParseError(line: line.number, problem: .unsupported(construct))
    }
    return .paragraph(try readParagraph())
  }

  // MARK: Blocks

  private mutating func readHeading() throws -> HelpBlock {
    guard let line = peek() else { preconditionFailure() }
    let hashes = line.text.prefix { $0 == "#" }.count
    let rest = line.text.dropFirst(hashes)
    guard rest.hasPrefix(" "), !rest.trimmingCharacters(in: .whitespaces).isEmpty else {
      throw HelpParseError(line: line.number, problem: .unsupported("heading without a space"))
    }
    if hashes == 1 { throw HelpParseError(line: line.number, problem: .secondTitle) }
    guard hashes <= 3 else {
      throw HelpParseError(line: line.number, problem: .unsupported("level-\(hashes) heading"))
    }
    advance()
    try requireBlankOrEnd()
    return .heading(level: hashes, text: try inline(String(rest.dropFirst()), line: line.number))
  }

  private mutating func readParagraph() throws -> HelpInline {
    guard let first = peek() else { preconditionFailure() }
    var parts: [String] = []
    while let line = peek(), !line.text.isEmpty {
      if !parts.isEmpty, Self.startsBlock(line.text) {
        throw HelpParseError(line: line.number, problem: .missingBlankLine)
      }
      if line.text.hasSuffix("\\") {
        throw HelpParseError(line: line.number, problem: .unsupported("backslash line break"))
      }
      parts.append(line.text.trimmingCharacters(in: .whitespaces))
      advance()
    }
    return try inline(parts.joined(separator: " "), line: first.number)
  }

  private mutating func readList(numbered: Bool) throws -> [HelpInline] {
    var items: [(line: Int, parts: [String])] = []
    while let line = peek(), !line.text.isEmpty {
      if let body = numbered ? Self.numberedItem(line.text) : Self.bulletItem(line.text) {
        if numbered, let found = Self.numberMarker(line.text), found != items.count + 1 {
          throw HelpParseError(
            line: line.number, problem: .numberedListOrder(expected: items.count + 1, found: found))
        }
        items.append((line.number, [body]))
      } else if line.text.hasPrefix("  "), !items.isEmpty {
        let body = line.text.trimmingCharacters(in: .whitespaces)
        if Self.bulletItem(body) != nil || Self.numberMarker(body) != nil {
          throw HelpParseError(line: line.number, problem: .unsupported("nested list"))
        }
        items[items.count - 1].parts.append(body)
      } else {
        throw HelpParseError(
          line: line.number, problem: .unsupported("list line that is neither an item nor indented"))
      }
      advance()
    }
    return try items.map { try inline($0.parts.joined(separator: " "), line: $0.line) }
  }

  private mutating func readTable() throws -> HelpBlock {
    var rows: [(line: Int, cells: [String])] = []
    while let line = peek(), line.text.hasPrefix("|") {
      guard line.text.count > 1, line.text.hasSuffix("|") else {
        throw HelpParseError(line: line.number, problem: .unsupported("table row without a closing |"))
      }
      rows.append((line.number, Self.cells(line.text)))
      advance()
    }
    try requireBlankOrEnd()
    guard rows.count >= 2, rows[1].cells.allSatisfy(Self.isSeparatorCell) else {
      throw HelpParseError(
        line: rows.count >= 2 ? rows[1].line : rows[0].line,
        problem: .unsupported("table without a |---| separator row"))
    }
    let width = rows[0].cells.count
    for row in rows where row.cells.count != width {
      throw HelpParseError(line: row.line, problem: .tableColumns(expected: width, found: row.cells.count))
    }
    let header = try rows[0].cells.map { try inline($0, line: rows[0].line) }
    let body = try rows.dropFirst(2).map { row in try row.cells.map { try inline($0, line: row.line) } }
    return .table(HelpTable(header: header, rows: body))
  }

  private mutating func readCode() throws -> HelpBlock {
    guard let open = peek() else { preconditionFailure() }
    let info = open.text.dropFirst(3)
    guard info.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }) else {
      throw HelpParseError(line: open.number, problem: .unsupported("code fence info \"\(info)\""))
    }
    advance()
    var body: [String] = []
    while let line = peek() {
      advance()
      if line.text == "```" {
        try requireBlankOrEnd()
        return .code(body.joined(separator: "\n"))
      }
      body.append(line.text)
    }
    throw HelpParseError(line: open.number, problem: .unterminatedCodeBlock)
  }

  private mutating func readCallout() throws -> HelpBlock {
    guard let first = peek() else { preconditionFailure() }
    var parts: [String] = []
    while let line = peek(), line.text.hasPrefix(">") {
      guard line.text.hasPrefix("> "), line.text.count > 2 else {
        throw HelpParseError(line: line.number, problem: .unsupported("block quote without \"> \""))
      }
      parts.append(String(line.text.dropFirst(2)))
      advance()
    }
    try requireBlankOrEnd()
    return .callout(try inline(parts.joined(separator: " "), line: first.number))
  }

  // MARK: Helpers

  /// Tables, headings, callouts and code end at a blank line; running into text is an error.
  private func requireBlankOrEnd() throws {
    if let next = peek(), !next.text.isEmpty {
      throw HelpParseError(line: next.number, problem: .missingBlankLine)
    }
  }

  private func inline(_ source: String, line: Int) throws -> HelpInline {
    do {
      return try HelpInline(source)
    } catch HelpInlineError.unsupported(let construct) {
      throw HelpParseError(line: line, problem: .unsupported(construct))
    } catch {
      throw HelpParseError(line: line, problem: .inline(String(describing: error)))
    }
  }

  private static func startsBlock(_ text: String) -> Bool {
    text.hasPrefix("#") || text.hasPrefix("|") || text.hasPrefix(">") || text.hasPrefix("```")
      || bulletItem(text) != nil || numberMarker(text) != nil || unsupportedBlockStart(text) != nil
  }

  private static func unsupportedBlockStart(_ text: String) -> String? {
    if text.hasPrefix(" ") { return "indented line" }
    if text.hasPrefix("* ") || text.hasPrefix("+ ") { return "bullet other than \"- \"" }
    if text.hasPrefix("<") { return "HTML block" }
    let trimmed = text.replacingOccurrences(of: " ", with: "")
    if trimmed.count >= 3, let mark = trimmed.first, "-*_=".contains(mark),
      trimmed.allSatisfy({ $0 == mark })
    {
      return "thematic break or setext underline"
    }
    return nil
  }

  private static func bulletItem(_ text: String) -> String? {
    text.hasPrefix("- ") ? String(text.dropFirst(2)) : nil
  }

  /// The number of a `N. ` list marker, if the line starts with one.
  private static func numberMarker(_ text: String) -> Int? {
    let digits = text.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, text.dropFirst(digits.count).hasPrefix(". ") else { return nil }
    return Int(digits)
  }

  private static func numberedItem(_ text: String) -> String? {
    guard numberMarker(text) != nil else { return nil }
    let digits = text.prefix { $0.isASCII && $0.isNumber }.count
    return String(text.dropFirst(digits + 2))
  }

  /// Splits `| a | b \| c |` into trimmed cells, keeping escaped pipes, and pipes inside a code
  /// span, as `|`.
  private static func cells(_ row: String) -> [String] {
    var cells: [String] = []
    var current = ""
    var escaped = false
    let inner = Array(row.dropFirst().dropLast())
    let code = InlineCodeSpans.mask(inner)
    for (index, character) in inner.enumerated() {
      if escaped {
        current.append(character == "|" ? "|" : "\\\(character)")
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == "|" && !code[index] {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        current.append(character)
      }
    }
    if escaped { current.append("\\") }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
  }

  private static func isSeparatorCell(_ cell: String) -> Bool {
    var body = Substring(cell)
    if body.hasPrefix(":") { body = body.dropFirst() }
    if body.hasSuffix(":") { body = body.dropLast() }
    return body.count >= 3 && body.allSatisfy { $0 == "-" }
  }
}
