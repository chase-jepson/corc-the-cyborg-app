import HelpCore
import XCTest

/// The Help parser reads the small Markdown subset the topics use and rejects everything else, so a
/// construct the Help window cannot draw fails a test instead of showing up as raw text (A15).
final class HelpMarkdownParserTests: XCTestCase {
  // MARK: Supported blocks

  func testReadsTheTitleAndAParagraphJoinedAcrossLines() throws {
    let document = try HelpMarkdownParser.parse("# Sessions\n\nA session is\none terminal.\n")

    XCTAssertEqual(document.title, "Sessions")
    XCTAssertEqual(document.blocks.map(\.kind), [.paragraph])
    XCTAssertEqual(plain(document.blocks[0]), ["A session is one terminal."])
  }

  func testReadsSecondAndThirdLevelHeadings() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n## Status colors\n\n### Waiting\n")

    XCTAssertEqual(document.blocks, [
      .heading(level: 2, text: try HelpInline("Status colors")),
      .heading(level: 3, text: try HelpInline("Waiting")),
    ])
  }

  func testReadsBulletItemsWithIndentedContinuationLines() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n- One\n  more.\n- Two\n")

    XCTAssertEqual(document.blocks.map(\.kind), [.bulletList])
    XCTAssertEqual(plain(document.blocks[0]), ["One more.", "Two"])
  }

  func testReadsANumberedListThatCountsFromOne() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n1. Open.\n2. Launch.\n   Now.\n")

    XCTAssertEqual(document.blocks.map(\.kind), [.numberedList])
    XCTAssertEqual(plain(document.blocks[0]), ["Open.", "Launch. Now."])
  }

  func testReadsATableWithItsHeaderAndRows() throws {
    let document = try HelpMarkdownParser.parse(
      "# T\n\n| Key | Action |\n|---|:---|\n| ⌘P | Quick Open |\n| ⌘L | Go to Line… |\n")

    guard case .table(let table) = document.blocks.first else {
      return XCTFail("expected a table, got \(document.blocks)")
    }
    XCTAssertEqual(table.header.map(\.plainText), ["Key", "Action"])
    XCTAssertEqual(table.rows.map { $0.map(\.plainText) }, [["⌘P", "Quick Open"], ["⌘L", "Go to Line…"]])
  }

  func testAnEscapedPipeStaysInsideItsCell() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n| A | B |\n|---|---|\n| x \\| y | z |\n")

    guard case .table(let table) = document.blocks.first else { return XCTFail("expected a table") }
    XCTAssertEqual(table.rows[0].map(\.plainText), ["x | y", "z"])
  }

  func testAPipeInsideACodeSpanStaysInsideItsCell() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n| Keys | Run |\n|---|---|\n| a | `ls | wc` |\n")

    guard case .table(let table) = document.blocks.first else { return XCTFail("expected a table") }
    XCTAssertEqual(table.rows[0].map(\.plainText), ["a", "ls | wc"])
  }

  func testDoubleBacktickCodeSpansHideTheirContentFromTheHTMLCheck() throws {
    XCTAssertNoThrow(try HelpInline("Type ``a`<b>`` here."))
    XCTAssertThrowsError(try HelpInline("Code ``a`b`` then <b>bold</b>."))
  }

  func testReadsAFencedCodeBlockVerbatim() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n```\nls -la\n  # not a heading\n```\n")

    XCTAssertEqual(document.blocks, [.code("ls -la\n  # not a heading")])
  }

  func testReadsABlockQuoteAsACallout() throws {
    let document = try HelpMarkdownParser.parse("# T\n\n> Waiting is a guess,\n> not proof.\n")

    XCTAssertEqual(document.blocks.map(\.kind), [.callout])
    XCTAssertEqual(plain(document.blocks[0]), ["Waiting is a guess, not proof."])
  }

  func testInlineRunsKeepCodeBoldAndLinks() throws {
    let inline = try HelpInline("Run `zsh`, **not** a path. See [Sessions](sessions.md).")

    XCTAssertEqual(inline.plainText, "Run zsh, not a path. See Sessions.")
    XCTAssertEqual(inline.links, ["sessions.md"])
    let code = inline.text.runs.first { $0.inlinePresentationIntent == .code }
    XCTAssertEqual(code.map { String(inline.text[$0.range].characters) }, "zsh")
  }

  // MARK: Strictness — every unknown construct is an error

  func testRejectsConstructsTheHelpWindowCannotDraw() {
    let rejected: [(String, String)] = [
      ("#### Deep heading", "fourth-level heading"),
      ("#NoSpace", "heading without a space"),
      ("* star bullet", "star bullet"),
      ("+ plus bullet", "plus bullet"),
      ("---", "thematic break"),
      ("<div>html</div>", "HTML block"),
      ("    indented code", "indented code"),
      ("![shot](shot.png)", "image"),
      ("Text with <b>html</b> inline.", "inline HTML"),
      ("A hard break\\\nhere.", "backslash line break"),
      ("- outer\n  - nested", "nested list"),
      ("2. starts at two", "numbered list not starting at 1"),
      ("1. one\n3. three", "numbered list that skips"),
      ("Para line\n- list right after", "list without a blank line before it"),
      ("- item\nlazy continuation", "unindented list continuation"),
      ("| a | b |\n| c | d |", "table without a separator row"),
      ("```\nnever closed", "unterminated code fence"),
      ("```swift code\n```", "fence with extra words"),
      (">no space", "block quote without a space"),
    ]
    for (body, label) in rejected {
      XCTAssertThrowsError(try HelpMarkdownParser.parse("# T\n\n\(body)\n"), label)
    }
  }

  func testATableRowWithTheWrongColumnCountIsAnError() {
    let markdown = "# T\n\n| A | B |\n|---|---|\n| 1 | 2 |\n| 3 |\n"

    XCTAssertThrowsError(try HelpMarkdownParser.parse(markdown)) { error in
      XCTAssertEqual(error as? HelpParseError, HelpParseError(line: 6, problem: .tableColumns(expected: 2, found: 1)))
    }
  }

  func testTrailingWhitespaceIsAnErrorWithItsLine() {
    XCTAssertThrowsError(try HelpMarkdownParser.parse("# T\n\nA break  \nhere.\n")) { error in
      XCTAssertEqual(error as? HelpParseError, HelpParseError(line: 3, problem: .trailingWhitespace))
    }
  }

  func testTabsAreAnError() {
    XCTAssertThrowsError(try HelpMarkdownParser.parse("# T\n\n\tindented\n")) { error in
      XCTAssertEqual(error as? HelpParseError, HelpParseError(line: 3, problem: .tab))
    }
  }

  func testTheFileMustStartWithOneTitle() {
    XCTAssertThrowsError(try HelpMarkdownParser.parse("Intro first.\n\n# T\n")) { error in
      XCTAssertEqual(error as? HelpParseError, HelpParseError(line: 1, problem: .missingTitle))
    }
    XCTAssertThrowsError(try HelpMarkdownParser.parse("# T\n\n# Again\n")) { error in
      XCTAssertEqual(error as? HelpParseError, HelpParseError(line: 3, problem: .secondTitle))
    }
  }

  func testReadsWindowsLineEndingsAndALeadingByteOrderMark() throws {
    let crlf = try HelpMarkdownParser.parse("# Git\r\n\r\n- One\r\n- Two\r\n")
    let bom = try HelpMarkdownParser.parse("\u{FEFF}# Git\n\nText.\n")

    XCTAssertEqual(crlf.title, "Git")
    XCTAssertEqual(plain(crlf.blocks[0]), ["One", "Two"])
    XCTAssertEqual(bom.title, "Git")
  }

  // MARK: Sections

  func testSplitsTheDocumentIntoSectionsAtSecondLevelHeadings() throws {
    let document = try HelpMarkdownParser.parse(
      "# Git\n\nIntro.\n\n## Commit and Push\n\nType a message.\n\n### Detail\n\nMore.\n\n## History\n\nLast 50.\n")

    XCTAssertEqual(document.sections.map(\.title), [nil, "Commit and Push", "History"])
    XCTAssertEqual(document.sections.map(\.id), ["top", "commit-and-push", "history"])
    XCTAssertEqual(document.sections[1].blocks.map(\.kind), [.heading, .paragraph, .heading, .paragraph])
  }

  // MARK: Helpers

  private func plain(_ block: HelpBlock) -> [String] {
    switch block {
    case .paragraph(let text), .callout(let text), .heading(_, let text): [text.plainText]
    case .bulletList(let items), .numberedList(let items): items.map(\.plainText)
    case .table, .code: []
    }
  }
}
