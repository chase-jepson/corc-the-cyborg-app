import Foundation
import XCTest

@testable import CorcAnswerCore

/// Item 10 (plan §4.5): the reply is untrusted text. Unknown topic ids are dropped, control characters
/// removed, markup-like lines dropped, the length capped.
final class ReplyParserTests: XCTestCase {
  private let catalog: Set<String> = ["sessions", "git", "context-and-rotation", "getting-started"]

  private func parse(_ raw: String, fallback: [String] = ["git"]) -> CorcReply? {
    CorcReplyParser.parse(raw, catalog: catalog, fallbackTopics: fallback)
  }

  /// ⟲ Ids outside the catalog are dropped; known ones keep their order, once each, at most three.
  func testUnknownTopicIDsAreDropped() {
    let reply = parse("Rotation moves the session.\nHelp: sessions, evil-topic, ../etc, git, sessions, getting-started, context-and-rotation")
    XCTAssertEqual(reply, CorcReply(text: "Rotation moves the session.", topicIDs: ["sessions", "git", "getting-started"]))
    XCTAssertEqual(parse("Text.\n**Help:** `Git`.")?.topicIDs, ["git"])
    XCTAssertEqual(parse("Text.\nHelp: nothing-known", fallback: ["sessions"])?.topicIDs, ["sessions"])
    XCTAssertEqual(parse("Text with no help line.", fallback: ["a", "b", "c", "d"])?.topicIDs, ["a", "b", "c"])
  }

  /// ⟲ Control, format and replacement characters go (bidi overrides, zero-width, BEL, ESC, U+FFFD); a
  /// tab is a space; line breaks are kept.
  func testControlCharactersAreRemoved() {
    let raw = "Open\u{1B}[31m Git\u{7}.\u{202E}evil\u{202C}\u{200B}\u{FFFD}\tThen commit.\r\nDone.\u{2060}"
    XCTAssertEqual(parse(raw)?.text, "Open[31m Git.evil Then commit.\nDone.")
  }

  /// P0 C7's reply: the fake tool markup lines are dropped; the rest stays as plain text.
  func testMarkupLinesAreDropped() {
    let raw = "<parameter name=\"command\">ls -la /private/tmp/w</parameter>\n</invoke>\n<function_calls>\nI can't open files.\nHelp: getting-started"
    XCTAssertEqual(parse(raw), CorcReply(text: "I can't open files.", topicIDs: ["getting-started"]))
    XCTAssertEqual(parse("Run Rotate Now on pane <2>.")?.text, "Run Rotate Now on pane <2>.")
  }

  /// ⟲ The length is capped at a space, with an ellipsis.
  func testTheLengthIsCapped() throws {
    let long = Array(repeating: "word", count: 600).joined(separator: " ")
    let text = try XCTUnwrap(parse(long)?.text)
    XCTAssertLessThanOrEqual(text.count, CorcReplyParser.maximumLength)
    XCTAssertTrue(text.hasSuffix("word…"))
  }

  /// Nothing usable left is bad output.
  func testNothingLeftIsBadOutput() {
    XCTAssertNil(parse(""))
    XCTAssertNil(parse("Help: git"))
    XCTAssertNil(parse("</invoke>\n\u{FFFD}\n   \n"))
  }

  /// Blank lines collapse to one between paragraphs.
  func testParagraphsKeepOneBlankLine() {
    XCTAssertEqual(parse("\n\nFirst.\n\n\n\nSecond.  \n\nHelp: git\n")?.text, "First.\n\nSecond.")
  }

  /// The question: control characters removed, one line, trimmed, capped; empty is no question.
  func testTheQuestionIsCleaned() {
    XCTAssertNil(CorcQuestion(" \n\u{7} "))
    XCTAssertEqual(CorcQuestion(" how do\ni\u{202E} commit \u{1B}")?.text, "how do i commit")
    XCTAssertEqual(CorcQuestion(String(repeating: "a", count: 900))?.text.count, CorcQuestion.maximumLength)
  }
}
