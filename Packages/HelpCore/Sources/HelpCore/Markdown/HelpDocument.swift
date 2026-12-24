import Foundation

/// One run of inline Markdown — a paragraph, list item, table cell, heading or callout — parsed by
/// Foundation into bold, italic, `code` and links.
public struct HelpInline: Equatable, Sendable {
  /// The Markdown source of the run.
  public let source: String
  /// The parsed runs, ready for `Text`.
  public let text: AttributedString
  /// Every link target in the run, as written (`sessions.md`, `https://…`).
  public let links: [String]

  /// Parses `source` as inline-only Markdown. Raw HTML and images are errors: the Help window
  /// cannot draw them.
  public init(_ source: String) throws {
    if let construct = Self.unsupportedConstruct(in: source) {
      throw HelpInlineError.unsupported(construct)
    }
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .throwError)
    let text = try AttributedString(markdown: source, options: options)
    self.source = source
    self.text = text
    self.links = text.runs.compactMap { $0.link?.relativeString }
  }

  /// Plain text that is not parsed as Markdown — the generated Keyboard Shortcuts page.
  public init(plain: String) {
    source = plain
    text = AttributedString(plain)
    links = []
  }

  /// The text without Markdown markup.
  public var plainText: String { String(text.characters) }

  /// `<tag` and `![` outside code spans. Foundation would keep HTML as literal text and drop the
  /// image, so both would render wrong.
  private static func unsupportedConstruct(in source: String) -> String? {
    let characters = Array(source)
    let code = InlineCodeSpans.mask(characters)
    for index in characters.indices.dropFirst() where !code[index] && !code[index - 1] {
      let previous = characters[index - 1]
      let character = characters[index]
      if previous == "!" && character == "[" { return "image" }
      if previous == "<", character.isLetter || character == "/" || character == "!" {
        return "inline HTML"
      }
    }
    return nil
  }
}

/// Inline code spans as CommonMark reads them: a run of N backticks up to the next run of exactly
/// N. A run with no partner is literal text.
enum InlineCodeSpans {
  /// For each character, whether it belongs to a code span, backticks included.
  static func mask(_ characters: [Character]) -> [Bool] {
    var mask = Array(repeating: false, count: characters.count)
    var index = 0
    while index < characters.count {
      guard characters[index] == "`" else {
        index += 1
        continue
      }
      let length = runLength(characters, at: index)
      var search = index + length
      var close: Int?
      while search < characters.count {
        if characters[search] == "`" {
          let run = runLength(characters, at: search)
          if run == length {
            close = search
            break
          }
          search += run
        } else {
          search += 1
        }
      }
      guard let close else {
        index += length
        continue
      }
      for covered in index..<(close + length) { mask[covered] = true }
      index = close + length
    }
    return mask
  }

  private static func runLength(_ characters: [Character], at start: Int) -> Int {
    var end = start
    while end < characters.count, characters[end] == "`" { end += 1 }
    return end - start
  }
}

public enum HelpInlineError: Error, Equatable {
  case unsupported(String)
}

/// A Markdown table: a header row and body rows with the same number of cells.
public struct HelpTable: Equatable, Sendable {
  public let header: [HelpInline]
  public let rows: [[HelpInline]]

  public init(header: [HelpInline], rows: [[HelpInline]]) {
    self.header = header
    self.rows = rows
  }
}

/// One block of a Help topic.
public enum HelpBlock: Equatable, Sendable {
  /// `##` (level 2) or `###` (level 3). The `#` title is `HelpDocument.title`, not a block.
  case heading(level: Int, text: HelpInline)
  case paragraph(HelpInline)
  case bulletList([HelpInline])
  case numberedList([HelpInline])
  case table(HelpTable)
  /// A fenced code block, verbatim.
  case code(String)
  /// A `> ` block quote, drawn as a callout box.
  case callout(HelpInline)

  public enum Kind: Equatable, Sendable {
    case heading, paragraph, bulletList, numberedList, table, code, callout
  }

  public var kind: Kind {
    switch self {
    case .heading: .heading
    case .paragraph: .paragraph
    case .bulletList: .bulletList
    case .numberedList: .numberedList
    case .table: .table
    case .code: .code
    case .callout: .callout
    }
  }

  /// Every inline run in the block, in reading order.
  public var inlines: [HelpInline] {
    switch self {
    case .heading(_, let text), .paragraph(let text), .callout(let text): [text]
    case .bulletList(let items), .numberedList(let items): items
    case .table(let table): table.header + table.rows.flatMap { $0 }
    case .code: []
    }
  }

  /// The block's words for search and snippets: inline runs without markup, code as written.
  public var plainText: String {
    if case .code(let code) = self { return code }
    return inlines.map(\.plainText).joined(separator: " ")
  }
}

/// A parsed Help topic: its title and the blocks below it.
public struct HelpDocument: Equatable, Sendable {
  public let title: String
  public let blocks: [HelpBlock]

  public init(title: String, blocks: [HelpBlock]) {
    self.title = title
    self.blocks = blocks
  }

  /// The document cut at each `##` heading. The first section holds the blocks before the first
  /// `##` (id `top`, no title); each later section starts with its heading.
  public var sections: [HelpSection] {
    var sections = [HelpSection(id: HelpSection.topID, title: nil, blocks: [])]
    for block in blocks {
      if case .heading(2, let text) = block {
        sections.append(
          HelpSection(id: HelpSection.anchor(for: text.plainText), title: text.plainText, blocks: [block]))
      } else {
        let last = sections.removeLast()
        sections.append(HelpSection(id: last.id, title: last.title, blocks: last.blocks + [block]))
      }
    }
    return sections
  }
}

/// A `##` section of a topic — the unit search results point at and the Help window scrolls to.
public struct HelpSection: Equatable, Sendable, Identifiable {
  public static let topID = "top"

  public let id: String
  /// The `##` heading text; nil for the part above the first heading.
  public let title: String?
  public let blocks: [HelpBlock]

  /// A heading's anchor: lowercase letters and digits, other runs of characters as one `-`.
  public static func anchor(for heading: String) -> String {
    let folded = heading.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    var anchor = ""
    for scalar in folded.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
        anchor.unicodeScalars.append(scalar)
      } else if !anchor.isEmpty && !anchor.hasSuffix("-") {
        anchor.append("-")
      }
    }
    while anchor.hasSuffix("-") { anchor.removeLast() }
    return anchor.isEmpty ? "section" : anchor
  }
}
