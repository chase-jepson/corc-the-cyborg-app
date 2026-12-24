import AppKit
import Foundation
import PlaybookCore
import XCTest

/// Plan §3.11 — PB4 issue 3, QA pass 3 B4: the report is agent text shown read-only, in blocks
/// (headings, paragraphs, lists, quotes, code, rules), each block's text inline Markdown, and only
/// `https` links open. A link to a file, a script or plain `http` keeps its words but loses the link.
/// The machine-readable findings block is hidden: its findings show in their own sections.
final class PlaybookDisplayReportTests: XCTestCase {
  private func links(in text: AttributedString) -> [String] {
    text.runs.compactMap { run in run.link.map { "\(String(text[run.range].characters))=\($0.absoluteString)" } }
  }

  /// ⟲ Only https links survive; the others keep their words, without a link.
  func testOnlyHTTPSLinksSurvive() {
    let report = PlaybookReportText.attributed(
      "See [docs](https://example.com/a), [plain](http://example.com), [file](file:///private/tmp/x), "
        + "[script](javascript:alert(1)), [mail](mailto:a@example.com) and <https://example.org>.")

    XCTAssertEqual(links(in: report), ["docs=https://example.com/a", "https://example.org=https://example.org"])
    XCTAssertEqual(
      String(report.characters),
      "See docs, plain, file, script, mail and https://example.org.")
  }

  /// ⟲ A block's text keeps its line breaks and spacing (inline-only, whitespace preserved).
  func testWhitespaceIsPreserved() {
    let report = PlaybookReportText.attributed("## Summary\n\n- one\n  - two\n**bold** end")

    XCTAssertEqual(String(report.characters), "## Summary\n\n- one\n  - two\nbold end")
  }

  func testIsOpenable() {
    XCTAssertTrue(PlaybookReportText.isOpenable(URL(string: "https://example.com/a")!))
    XCTAssertTrue(PlaybookReportText.isOpenable(URL(string: "HTTPS://EXAMPLE.COM")!))
    XCTAssertFalse(PlaybookReportText.isOpenable(URL(string: "http://example.com")!))
    XCTAssertFalse(PlaybookReportText.isOpenable(URL(string: "https:///no-host")!))
    XCTAssertFalse(PlaybookReportText.isOpenable(URL(string: "file:///private/tmp/x")!))
    XCTAssertFalse(PlaybookReportText.isOpenable(URL(string: "mailto:a@example.com")!))
    XCTAssertFalse(PlaybookReportText.isOpenable(URL(string: "x-apple.systempreferences:com.apple")!))
  }

  /// ⟲ A huge report is cut for display (the file itself is whole; Show in Finder opens it).
  func testAHugeReportIsCutForDisplay() {
    let short = PlaybookReportText.shown("Short [link](https://example.com).", findingsShownAbove: false)
    XCTAssertFalse(short.isCut)
    XCTAssertEqual(short.shownText, "Short link.")

    let long = String(repeating: "a", count: PlaybookReportText.displayLimit + 10)
    let shown = PlaybookReportText.shown(long, findingsShownAbove: false)
    XCTAssertTrue(shown.isCut)
    XCTAssertEqual(shown.shownText.count, PlaybookReportText.displayLimit)
  }

  /// ⟲ review-pbfix MED-1: the window lays out at most `maximumBlocks` blocks (each one a view), then
  /// says the report was cut. 25,000 one-line list items in 100,000 characters made 25,000 views:
  /// seconds of layout and gigabytes. A report with exactly that many blocks is whole.
  func testTheBlockCountIsCapped() {
    let cap = PlaybookReportText.maximumBlocks
    XCTAssertEqual(cap, 1_500)
    for many in [
      String(repeating: "- a\n", count: PlaybookReportText.displayLimit / 4),
      String(repeating: "a\n\n", count: PlaybookReportText.displayLimit / 3),
      String(repeating: "```\na\n```\n", count: PlaybookReportText.displayLimit / 10),
    ] {
      let shown = PlaybookReportText.shown(many, findingsShownAbove: false)
      XCTAssertEqual(shown.blocks.count, cap)
      XCTAssertTrue(shown.isCut)
    }

    let whole = PlaybookReportText.shown(String(repeating: "- a\n", count: cap) + "\n\n", findingsShownAbove: false)
    XCTAssertEqual(whole.blocks.count, cap)
    XCTAssertFalse(whole.isCut)
    let oneMore = PlaybookReportText.shown(String(repeating: "- a\n", count: cap) + "\ntail", findingsShownAbove: false)
    XCTAssertEqual(oneMore.blocks.count, cap)
    XCTAssertTrue(oneMore.isCut)
  }

  /// ⟲ review-pbfix round 2 LOW-C: one block holds at most `maximumBlockLines` lines — one code block
  /// of 50,000 short lines laid out at once (1.8 s, 366 MB) — and the report is cut there, as at the
  /// block cap. Code, a table, a paragraph, a quote and a list item alike; exactly the cap is whole.
  func testABlockHoldsAtMostTheLineCap() {
    let cap = PlaybookReportText.maximumBlockLines
    XCTAssertEqual(cap, 2_000)
    let many = PlaybookReportText.displayLimit / 3
    for (what, report) in [
      ("code", "```\n" + String(repeating: "a\n", count: many) + "```\n\nafter"),
      ("table", String(repeating: "|a\n", count: many) + "\nafter"),
      ("paragraph", String(repeating: "a\n", count: many) + "\nafter"),
      ("quote", String(repeating: "> a\n", count: many / 2) + "\nafter"),
      ("list item", "- a\n" + String(repeating: "b\n", count: many) + "\nafter"),
    ] {
      let shown = PlaybookReportText.shown(report, findingsShownAbove: false)
      XCTAssertEqual(shown.blocks.count, 1, what)
      XCTAssertEqual(shown.blocks.first?.shownText.split(separator: "\n", omittingEmptySubsequences: false).count, cap, what)
      XCTAssertTrue(shown.isCut, what)
    }

    let whole = PlaybookReportText.shown("```\n" + String(repeating: "a\n", count: cap) + "```", findingsShownAbove: false)
    XCTAssertEqual(whole.blocks.first?.shownText.split(separator: "\n").count, cap)
    XCTAssertFalse(whole.isCut)
  }

  // MARK: Blocks (QA pass 3 B4)

  /// A report as a live run wrote it (QA pass 3): CommandOS's header, a rule, the agent's text with a
  /// heading, bold lines, a numbered list with nested bullets, the findings block, and links.
  private static let liveReport = """
    # Docs drift — 2026-09-30 20:50

    - Outcome: Completed
    - Findings: 2 new · 2 still open

    ---

    ## Audit Report

    I've reviewed the README.md against the code.

    **Confirmed Open Findings:**

    1. **F-2** is still open - README.md:7 says `--release`.
    4. **Broken documentation links** - README.md:13 contains:
       - `https://example.com/qa-pb-docs` - a placeholder
       - `file:///etc/hosts` - the hosts file

    ```playbook-findings
    {"version":1,"findings":[
     {"id":"F-1","status":"open","severity":"medium","title":"T","location":"README.md:8","detail":"D"}
    ]}
    ```

    QA links: [https link](https://example.com/qa) and [file link](file:///etc/hosts).
    """

  /// ⟲ Headings, rules, lists (numbers kept, nesting shown) and paragraphs read as blocks, not as raw
  /// `#`, `---` and `-` text; the findings block is not shown when its findings are. The agent's
  /// headings sit one level below CommandOS's title.
  func testALiveReportReadsAsBlocks() {
    let shown = PlaybookReportText.shown(Self.liveReport, findingsShownAbove: true)

    XCTAssertEqual(
      shown.blocks.map(\.described),
      [
        "h1 Docs drift — 2026-09-30 20:50",
        "li0 • Outcome: Completed",
        "li0 • Findings: 2 new · 2 still open",
        "rule",
        "h3 Audit Report",
        "p I've reviewed the README.md against the code.",
        "p Confirmed Open Findings:",
        "li0 1. F-2 is still open - README.md:7 says --release.",
        "li0 4. Broken documentation links - README.md:13 contains:",
        "li1 • https://example.com/qa-pb-docs - a placeholder",
        "li1 • file:///etc/hosts - the hosts file",
        "p QA links: https link and file link.",
      ])
    XCTAssertFalse(shown.isCut)
    XCTAssertEqual(shown.blocks.flatMap(\.links), ["https://example.com/qa"])
  }

  private static let liveFindingsCode = PlaybookReportBlock.code(
    "{\"version\":1,\"findings\":[\n {\"id\":\"F-1\",\"status\":\"open\",\"severity\":\"medium\",\"title\":\"T\","
      + "\"location\":\"README.md:8\",\"detail\":\"D\"}\n]}")

  /// ⟲ The findings block is hidden only while the window shows its findings above the report (a
  /// completed run with no breach), and the named constant can show it anyway. A run whose findings
  /// were unreadable, or not recorded (a fence breach, a failure), shows the block: it is the only
  /// place in the window that says what the agent claimed (review-pbfix MED-2).
  func testTheFindingsBlockIsHiddenOnlyWhileItsFindingsAreShown() {
    XCTAssertFalse(PlaybookReportText.showsFindingsBlock)
    XCTAssertFalse(PlaybookReportText.shown(Self.liveReport, findingsShownAbove: true).blocks.contains(Self.liveFindingsCode))
    XCTAssertTrue(PlaybookReportText.shown(Self.liveReport, findingsShownAbove: false).blocks.contains(Self.liveFindingsCode))
    XCTAssertTrue(
      PlaybookReportText.shown(Self.liveReport, findingsShownAbove: true, showsFindingsBlock: true).blocks.contains(
        Self.liveFindingsCode))
  }

  /// ⟲ A findings block the runner could not read (bad JSON: "findings unreadable") is shown, so the
  /// window says why (review-pbfix MED-2, case 1).
  func testAnUnreadableFindingsBlockIsShown() {
    let report = """
      Summary.

      ```playbook-findings
      {"version":1, "findings": [ this is not json ]}
      ```
      """
    XCTAssertEqual(FindingsBlock.parse(report: report), .unreadable("The playbook-findings block is not valid JSON."))

    XCTAssertTrue(PlaybookReportText.shown(report, findingsShownAbove: false).shownText.contains("not json"))
  }

  /// ⟲ Only the block the runner read is hidden: the LAST closed backtick `playbook-findings` block,
  /// found on the raw report with the runner's own line ends. An earlier one (an echo of the format),
  /// other code and a tilde fence the runner does not read are shown.
  func testOnlyTheBlockTheRunnerReadIsHidden() {
    let report = """
      ```json
      {"a":1}
      ```

      ~~~playbook-findings
      tilde
      ~~~

      ```playbook-findings
      echo of the format
      ```

      Done.

         ````playbook-findings
      the one the runner read
      ````
      """

    XCTAssertEqual(
      PlaybookReportText.shown(report, findingsShownAbove: true).blocks.map(\.described),
      ["code {\"a\":1}", "code tilde", "code echo of the format", "p Done."])
  }

  /// ⟲ A block the runner never read is never hidden, even for a run with findings: the window used to
  /// decide on the cleaned text, where a hidden character after the fence word, or a carriage return
  /// the runner splits lines at, made a different block than the runner's (review-pbfix MED-2,
  /// case 3). Here the runner read the last, plain block; the trick blocks before it show.
  func testATrickFenceTheRunnerDidNotReadIsShown() {
    for trick in ["\u{2060}", "\u{200E}", "\u{202E}", "\u{FEFF}", "\u{200D}"] {
      let report = "Intro.\n\n```playbook-findings\(trick)\nTRICK TEXT\n```\n\nOutro."
      XCTAssertEqual(FindingsBlock.parse(report: report), .unreadable("The report has no playbook-findings block."))
      let shown = PlaybookReportText.shown(report, findingsShownAbove: true)
      XCTAssertTrue(shown.shownText.contains("TRICK TEXT"), "U+\(String(trick.unicodeScalars.first!.value, radix: 16))")
    }
    let carriageReturn = "Intro.\n\n```playbook-\rfindings\nCR TEXT\n```\n\nOutro."
    XCTAssertEqual(FindingsBlock.parse(report: carriageReturn), .unreadable("The report has no playbook-findings block."))
    XCTAssertTrue(PlaybookReportText.shown(carriageReturn, findingsShownAbove: true).shownText.contains("CR TEXT"))
  }

  /// ⟲ A findings block whose lines end in CRLF or a lone CR is still the runner's block: it is hidden,
  /// and the text around it shows as it was.
  func testRunnerLineEndsFindTheSameBlock() {
    let report = "Intro.\r\n\r\n```playbook-findings\r{\"version\":1,\"findings\":[]}\r```\r\n\r\nOutro."
    guard case .readable = FindingsBlock.parse(report: report) else { return XCTFail("the runner did not read it") }

    XCTAssertEqual(
      PlaybookReportText.shown(report, findingsShownAbove: true).blocks.map(\.described), ["p Intro.", "p Outro."])
  }

  /// ⟲ A line that starts with three backticks but has a backtick in what follows is not a fence
  /// (CommonMark): it reads as text with inline code, and none of it is dropped.
  func testABacktickLineThatIsNotAFenceKeepsItsText() {
    let shown = PlaybookReportText.shown("```playbook-findings {\"a\":1}```\n\nOutro.", findingsShownAbove: false)

    XCTAssertEqual(shown.blocks.map(\.described), ["p playbook-findings {\"a\":1}", "p Outro."])
  }

  /// ⟲ Each block's text is cleaned after it is parsed: a character reference cannot bring back a
  /// hidden or line-breaking character in a heading, list item, quote or paragraph. Code is never
  /// parsed, so a reference there stays the literal text it is.
  func testEveryBlockIsCleanedAfterParsing() {
    let report = """
      ## Head&#x202E;ing&#8238;

      - item &rlm;one&#x200B;

      > quote &#x2028;two &#7;

      para &#x202E;graph

      ```
      code &#x202E;
      ```
      """
    let shown = PlaybookReportText.shown(report, findingsShownAbove: false)

    XCTAssertEqual(
      shown.blocks.map(\.described),
      ["h3 Heading", "li0 • item one", "q quote \ntwo ", "p para graph", "code code &#x202E;"])
    for block in shown.blocks {
      for scalar in block.shownText.unicodeScalars {
        let category = scalar.properties.generalCategory
        XCTAssertFalse(category == .format, "\(block.described)")
        XCTAssertFalse(category == .control && scalar != "\n" && scalar != "\t", "\(block.described)")
      }
    }
  }

  /// ⟲ Copy Report (corc, review-pbfix round): the plain text of the report exactly as the window
  /// shows it — cleaned, the findings block in or out as in the view, list markers and nesting kept,
  /// a blank line between blocks and none between list items.
  func testCopyReportIsThePlainTextAsShown() {
    let shown = PlaybookReportText.shown(Self.liveReport, findingsShownAbove: true)

    XCTAssertEqual(
      shown.plainText,
      """
      Docs drift — 2026-09-30 20:50

      • Outcome: Completed
      • Findings: 2 new · 2 still open

      ---

      Audit Report

      I've reviewed the README.md against the code.

      Confirmed Open Findings:

      1. F-2 is still open - README.md:7 says --release.
      4. Broken documentation links - README.md:13 contains:
        • https://example.com/qa-pb-docs - a placeholder
        • file:///etc/hosts - the hosts file

      QA links: https link and file link.
      """)
    XCTAssertTrue(PlaybookReportText.shown(Self.liveReport, findingsShownAbove: false).plainText.contains("{\"version\":1"))
  }

  /// Quotes keep "> " on each line, code is copied as written, and a list item's second line lines
  /// up under its text.
  func testCopyReportQuotesCodeAndItemLines() {
    let shown = PlaybookReportText.shown(
      "> a\n> b\n\n```\nx\n  y\n```\n\n12. first\nsecond &#x202E;line", findingsShownAbove: false)

    XCTAssertEqual(shown.plainText, "> a\n> b\n\nx\n  y\n\n12. first\n    second line")
  }

  /// ⟲ review-pbfix LOW-2: the agent's text cannot pass for CommandOS's header. CommandOS writes a `#`
  /// title and `- ` lines, then a rule; every heading after that rule shows one level lower, so the
  /// only top-level heading is CommandOS's title. The agent's own heading order is kept.
  func testAgentHeadingsSitBelowCommandOSsTitle() {
    let report = """
      # Docs drift — 2026-09-30 20:50

      - Outcome: Completed

      ---

      # Docs drift — 2026-09-30 20:50

      - Outcome: Completed

      ## Findings

      ###### Deepest
      """

    XCTAssertEqual(
      PlaybookReportText.shown(report, findingsShownAbove: false).blocks.map(\.described),
      [
        "h1 Docs drift — 2026-09-30 20:50", "li0 • Outcome: Completed", "rule",
        "h2 Docs drift — 2026-09-30 20:50", "li0 • Outcome: Completed", "h3 Findings", "h6 Deepest",
      ])
  }

  /// ⟲ QA4 LOW-5(a): a lowered agent heading (`##` → level 3 and below) showed SMALLER than the body
  /// text. No heading is ever smaller than the body, at any level.
  func testNoHeadingIsSmallerThanTheBody() {
    let body = NSFont.preferredFont(forTextStyle: .body).pointSize
    XCTAssertLessThan(NSFont.preferredFont(forTextStyle: .subheadline).pointSize, body, "the cause: level 3+ was Subheadline")
    for level in 1...6 {
      XCTAssertGreaterThanOrEqual(Self.pointSize(level), body, "level \(level)")
    }
  }

  /// ⟲ QA pass 5 B8: below CommandOS's title every heading was Headline, so the agent's `#` and `##`
  /// looked alike. Levels 1, 2 and 3 are Title 2, Title 3 and Headline — each one text style smaller
  /// than the one above — and deeper levels stay Headline.
  func testEachOfTheFirstThreeLevelsIsOneStyleSmaller() {
    XCTAssertEqual(
      (1...6).map(PlaybookReportHeadingStyle.init(level:)), [.title2, .title3] + Array(repeating: .headline, count: 4))
    XCTAssertGreaterThan(Self.pointSize(1), Self.pointSize(2))
    XCTAssertGreaterThan(Self.pointSize(2), Self.pointSize(3))
  }

  private static func pointSize(_ level: Int) -> CGFloat {
    let style: NSFont.TextStyle =
      switch PlaybookReportHeadingStyle(level: level) {
      case .title2: .title2
      case .title3: .title3
      case .headline: .headline
      }
    return NSFont.preferredFont(forTextStyle: style).pointSize
  }

  /// ⟲ A report without CommandOS's header shape is all agent text: every heading is lowered.
  func testWithoutCommandOSsHeaderEveryHeadingIsLowered() {
    XCTAssertEqual(
      PlaybookReportText.shown("## Two\n\n# One", findingsShownAbove: false).blocks.map(\.described),
      ["h3 Two", "h2 One"])
  }

  /// ⟲ review-pbfix MED-3: a line that reads like a link reference definition stays visible. Each
  /// block is parsed on its own, so such a line at a block's start was taken as a definition and
  /// dropped, and a definition's quoted title could hide any text.
  func testReferenceDefinitionLinesStayVisible() {
    let report = """
      See the README section [1] and the config [2].

      [1]: https://github.com/example/app#readme
      [2]: https://github.com/example/app/blob/main/config.yml "the config file"
      """
    let shown = PlaybookReportText.shown(report, findingsShownAbove: false)

    XCTAssertEqual(
      shown.blocks.map(\.described),
      [
        "p See the README section [1] and the config [2].",
        "p [1]: https://github.com/example/app#readme\n"
          + "[2]: https://github.com/example/app/blob/main/config.yml \"the config file\"",
      ])
    // Bare https URLs link, as anywhere in a report.
    XCTAssertEqual(
      shown.blocks.flatMap(\.links),
      ["https://github.com/example/app#readme", "https://github.com/example/app/blob/main/config.yml"])
  }

  /// ⟲ No definition can hide text anywhere: a title, a label with an escaped bracket or one split
  /// over two lines, in a list item, or after a blank line in a quote. A link at a line's start
  /// still links.
  func testAReferenceDefinitionCannotHideText() {
    let report = """
      Summary.

      [x]: https://example.com "Anything at all, title text"
      The rest.

      [a\\]b]: https://example.com/label

      [split
      label]: https://example.com/split

      - [y]: https://example.com/item "item title"

      > intro
      >
      > [q]: https://example.com/q "quote title"

      [docs](https://example.com/docs) at a line start.
      """
    let text = PlaybookReportText.shown(report, findingsShownAbove: false).shownText

    for kept in [
      "Anything at all, title text", "The rest.", "https://example.com/label", "label]: https://example.com/split",
      "item title", "quote title", "docs at a line start.",
    ] {
      XCTAssertTrue(text.contains(kept), kept)
    }
    let links = PlaybookReportText.shown(report, findingsShownAbove: false).blocks.flatMap(\.links)
    XCTAssertTrue(links.contains("https://example.com/docs"))
    XCTAssertTrue(links.allSatisfy { $0.hasPrefix("https://") }, "\(links)")
  }

  /// ⟲ Links are filtered in every kind of block, not only paragraphs.
  func testLinksAreFilteredInEveryBlock() {
    let report = """
      # [h](file:///etc/passwd) [ok](https://example.com/h)

      - [li](http://example.com) [ok](https://example.com/li)

      > [q](javascript:alert(1)) [ok](https://example.com/q)
      """

    XCTAssertEqual(
      PlaybookReportText.shown(report, findingsShownAbove: false).blocks.flatMap(\.links),
      ["https://example.com/h", "https://example.com/li", "https://example.com/q"])
  }

  /// Tables show verbatim in a fixed-width block; `*`, `+` and `1)` items are list items, and the
  /// line after an item continues it; `**bold**` at the start of a line is not an item.
  func testTablesAndOtherListMarkers() {
    let report = """
      | Severity | Where |
      |---|---|
      | High | A.swift |

      * star
      + plus
      2) paren
      continues the item

      **bold** line
      """

    XCTAssertEqual(
      PlaybookReportText.shown(report, findingsShownAbove: false).blocks.map(\.described),
      [
        "code | Severity | Where |\n|---|---|\n| High | A.swift |", "li0 • star", "li0 • plus",
        "li0 2. paren\ncontinues the item", "p bold line",
      ])
  }
}

extension PlaybookReportBlock {
  /// The text a block shows.
  var shownText: String {
    switch self {
    case .heading(_, let text), .paragraph(let text), .listItem(_, _, let text), .quote(let text):
      String(text.characters)
    case .code(let code): code
    case .rule: ""
    }
  }

  /// Every link target the block keeps.
  var links: [String] {
    switch self {
    case .heading(_, let text), .paragraph(let text), .listItem(_, _, let text), .quote(let text):
      text.runs.compactMap { $0.link?.absoluteString }
    case .code, .rule: []
    }
  }

  /// "h2 Text", "li1 • Text", "p Text", "q Text", "code Text", "rule".
  var described: String {
    switch self {
    case .heading(let level, _): "h\(level) \(shownText)"
    case .paragraph: "p \(shownText)"
    case .listItem(let marker, let depth, _): "li\(depth) \(marker) \(shownText)"
    case .quote: "q \(shownText)"
    case .code: "code \(shownText)"
    case .rule: "rule"
    }
  }
}

extension PlaybookShownReport {
  /// Every block's text, one block per line.
  var shownText: String { blocks.map(\.shownText).joined(separator: "\n") }
}
