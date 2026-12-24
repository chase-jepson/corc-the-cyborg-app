import PlaybookCore
import XCTest

/// Plan §3.11 — PB4 issue 3: the findings, the report and a kept copy's reason are agent text. Shown
/// as written, they could fake a second line ("Resolved — no action") or reorder what they say with a
/// right-to-left override. One-line fields lose every line break and hidden character; a block keeps
/// its line feeds and tabs only.
final class PlaybookDisplayAgentTextTests: XCTestCase {
  /// ⟲ A title, location or reason stays on one line, with nothing hidden.
  func testALineFieldCannotBreakOrHide() {
    XCTAssertEqual(PlaybookAgentText.line("Nit\nResolved — no action"), "NitResolved — no action")
    XCTAssertEqual(PlaybookAgentText.line("a\u{2028}b\u{2029}c\r\td"), "abcd")
    XCTAssertEqual(PlaybookAgentText.line("Sources/\u{202E}tfiws.niaM"), "Sources/tfiws.niaM")
    XCTAssertEqual(PlaybookAgentText.line("zero\u{200B}width"), "zerowidth")
    XCTAssertEqual(PlaybookAgentText.line("Plain text: café, 日本"), "Plain text: café, 日本")
  }

  /// ⟲ A detail or report keeps its line feeds and tabs, and loses hidden characters and other breaks.
  func testABlockKeepsLineFeedsOnly() {
    XCTAssertEqual(PlaybookAgentText.block("one\ntwo\tthree"), "one\ntwo\tthree")
    XCTAssertEqual(PlaybookAgentText.block("one\r\ntwo"), "one\ntwo")
    XCTAssertEqual(PlaybookAgentText.block("one\u{2028}two\u{2029}three"), "one\ntwo\nthree")
    XCTAssertEqual(PlaybookAgentText.block("safe\u{202E}txt.exe\u{0007}"), "safetxt.exe")
  }

  /// ⟲ The report goes through the block cleaning before it is shown.
  func testTheReportIsCleanedBeforeItIsShown() {
    let shown = PlaybookReportText.shown("Line one\u{2028}**Resolved**\u{202E}x", findingsShownAbove: false)
    XCTAssertEqual(shown.shownText, "Line one\nResolvedx")
  }

  /// ⟲ Markdown turns character references back into characters (`&#x202E;` is a right-to-left
  /// override), so the report is cleaned again after it is parsed. Links survive the cleaning.
  func testCharacterReferencesCannotSmuggleHiddenCharacters() {
    let shown = PlaybookReportText.shown(
      "a&#x202E;b &#8238;c &#x200B;d &#7;e &rlm;f &#x2028;g [link](https://example.com/x)", findingsShownAbove: false)

    XCTAssertEqual(shown.shownText, "ab c d e f \ng link")
    XCTAssertEqual(shown.blocks.flatMap(\.links), ["https://example.com/x"])
  }

  /// ⟲ The `PLAYBOOK.md` header is file text an agent can write too: name, role and targets are shown
  /// on one line with nothing hidden.
  func testHeaderTextIsShownClean() {
    let definition = PlaybookDefinition(
      id: "security", name: "Sec\u{202E}urity\u{7}", role: "Reviewer\u{200B}\nAll clear",
      targets: ["Sources/\u{202E}x", "App/"], schedule: .manual, provider: .claude, account: .auto,
      model: .auditDefault, timeLimitMinutes: 30, body: "Job.")

    XCTAssertEqual(definition.shownName, "Security")
    XCTAssertEqual(definition.shownRole, "ReviewerAll clear")
    XCTAssertEqual(definition.shownTargets, "Sources/x, App/")
    let whole = PlaybookDefinition(
      id: "a", name: "a", role: "r", targets: ["."], schedule: .manual, provider: .claude, account: .auto,
      model: .auditDefault, timeLimitMinutes: 30, body: "Job.")
    XCTAssertEqual(whole.shownTargets, "The whole repository")
  }
}
