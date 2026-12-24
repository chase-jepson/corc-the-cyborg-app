import Foundation

/// A run's report as the Playbooks window shows it (plan §3.11, QA pass 3 B4): agent text, read-only,
/// in blocks — headings, paragraphs, list items, quotes, code, rules (`PlaybookReportBlock`) — each
/// block's text inline Markdown with its line breaks kept and only `https` links. The report can quote
/// anything the audited repository holds, so a link to a file, a script, a custom URL scheme or plain
/// `http` keeps its words and loses the link.
public enum PlaybookReportText {
  /// The most report characters the window lays out; the file itself is whole (Show in Finder).
  public static let displayLimit = 100_000
  /// The most blocks the window lays out (review-pbfix MED-1): each is a view, and 25,000 one-line
  /// items fit in `displayLimit` characters. Past it the report is cut, as for the character limit.
  public static let maximumBlocks = 1_500
  /// The most lines one block holds (review-pbfix round 2 LOW-C): one code block of 50,000 short lines
  /// is one view laid out at once. Past it the report is cut there, as at `maximumBlocks`.
  public static let maximumBlockLines = 2_000

  /// Whether the report shows the fenced `playbook-findings` block the runner read, while the window
  /// shows its findings in their own sections above the report. Off: that block is machine-readable
  /// JSON. The file keeps it (Show Run in Finder).
  public static let showsFindingsBlock = false

  /// The report as shown: the findings block the runner read taken out (only when
  /// `findingsShownAbove` and not `showsFindingsBlock`), cleaned (`PlaybookAgentText.block`), at most
  /// `displayLimit` characters, `maximumBlocks` blocks and `maximumBlockLines` lines a block of it,
  /// read into blocks, and whether it was cut.
  ///
  /// `findingsShownAbove`: the window shows this run's findings (a completed run with no breach). A
  /// run whose findings were unreadable or not recorded keeps the block: it is then the only place in
  /// the window that says what the agent claimed (review-pbfix MED-2). The block is found on the RAW
  /// report with the runner's own rules (`FindingsBlock.lastBlockLines`), never on the cleaned text,
  /// where a hidden character or a carriage return could make it a different block.
  public static func shown(
    _ report: String, findingsShownAbove: Bool, showsFindingsBlock: Bool = showsFindingsBlock
  ) -> PlaybookShownReport {
    var source = report
    if findingsShownAbove, !showsFindingsBlock, let block = FindingsBlock.lastBlockLines(in: report) {
      source.removeSubrange(block)
    }
    let clean = PlaybookAgentText.block(source)
    let isLong = clean.count > displayLimit
    let read = PlaybookReportReader.blocks(isLong ? String(clean.prefix(displayLimit)) : clean)
    return PlaybookShownReport(blocks: loweringAgentHeadings(read.blocks), isCut: isLong || read.isCut)
  }

  /// Corc's own header is the blocks before the first rule: `RunReportText` writes a `#` title
  /// and `- ` lines there, then `---`, and the agent's text follows. Every heading in the agent's text
  /// shows one level lower (review-pbfix LOW-2), so the only top-level heading is Corc's title
  /// and the agent cannot pass its text off as that header; the agent's own heading order is kept. A
  /// report without that shape is all agent text.
  static func loweringAgentHeadings(_ blocks: [PlaybookReportBlock]) -> [PlaybookReportBlock] {
    let agentStart: Int =
      if case .heading(level: 1, _)? = blocks.first { blocks.firstIndex(of: .rule).map { $0 + 1 } ?? blocks.count }
      else { 0 }
    return blocks.enumerated().map { index, block in
      guard index >= agentStart, case .heading(let level, let text) = block else { return block }
      return .heading(level: min(level + 1, 6), text: text)
    }
  }

  /// One block's inline Markdown: whitespace kept, no line taken as a link reference definition, links
  /// other than `https` removed, cleaned again after parsing.
  public static func attributed(_ markdown: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    let source = keepingDefinitionLines(markdown)
    var text = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
    for run in text.runs {
      if let link = run.link, !isOpenable(link) {
        text[run.range].link = nil
      }
    }
    // Character references (`&#x202E;`) come back as characters in the parse: clean again.
    return PlaybookAgentText.block(text)
  }

  /// A line that starts with `[` (after up to three spaces) gets a zero-width space in front, so the
  /// parser never takes it as a link reference definition: one would vanish, with any text in its
  /// quoted title (review-pbfix MED-3). A definition can only start a line, and a link at a line's
  /// start still parses. The zero-width space is a format character, so the cleaning after the parse
  /// removes it again.
  static func keepingDefinitionLines(_ markdown: String) -> String {
    markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      let indent = line.prefix { $0 == " " }
      guard indent.count <= 3, line.dropFirst(indent.count).first == "[" else { return String(line) }
      return "\u{200B}" + line
    }.joined(separator: "\n")
  }

  /// Only an `https` URL with a host opens (in the default browser).
  public static func isOpenable(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
  }
}

/// A report ready for the window: its blocks, and whether it was cut at `displayLimit`.
public struct PlaybookShownReport: Equatable, Sendable {
  public let blocks: [PlaybookReportBlock]
  public let isCut: Bool

  /// The report as plain text, exactly as the window shows it (Copy Report): each block's text, list
  /// items with their markers and nesting, quotes with "> ", code as written, a rule as "---"; a blank
  /// line between blocks and none between list items.
  public var plainText: String {
    var text = ""
    for (index, block) in blocks.enumerated() {
      if index > 0 {
        let isListRun: Bool =
          if case .listItem = block, case .listItem = blocks[index - 1] { true } else { false }
        text += isListRun ? "\n" : "\n\n"
      }
      text += Self.plainText(of: block)
    }
    return text
  }

  private static func plainText(of block: PlaybookReportBlock) -> String {
    switch block {
    case .heading(_, let text), .paragraph(let text):
      return String(text.characters)
    case .listItem(let marker, let depth, let text):
      let indent = String(repeating: "  ", count: depth)
      let lines = String(text.characters).split(separator: "\n", omittingEmptySubsequences: false)
      let under = indent + String(repeating: " ", count: marker.count + 1)
      return ([indent + marker + " " + (lines.first ?? "")] + lines.dropFirst().map { under + $0 }).joined(separator: "\n")
    case .quote(let text):
      return String(text.characters).split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    case .code(let code):
      return code
    case .rule:
      return "---"
    }
  }
}

/// The text style a report heading shows in. Each of the first three levels is one text style smaller
/// than the one above (QA pass 5 B8: every heading below Corc's title was Headline, so the agent's
/// `#` and `##` looked alike): Corc's `#` title as Title 2 (the page title's size), the agent's
/// `#` — one level lower (`loweringAgentHeadings`) — as Title 3, and every deeper heading as Headline,
/// bold at the body's size. There is no smaller style: a lowered heading once showed below the body
/// text (QA pass 4 LOW-5).
public enum PlaybookReportHeadingStyle: Equatable, Sendable {
  case title2
  case title3
  case headline

  public init(level: Int) {
    switch level {
    case ...1: self = .title2
    case 2: self = .title3
    default: self = .headline
    }
  }
}
