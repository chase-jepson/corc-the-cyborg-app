import Foundation
import TerminalCore
import XCTest

/// codex-cli 0.157.1 asks the terminal for its colors (`OSC 10 ; ?` and `OSC 11 ; ?`) at start and
/// never draws if the answers come later than ~0.3 s (measured 2026-09-27: 0.2 s draws, 0.5 s never).
/// The responder answers from the PTY read loop, before any view exists.
final class TerminalColorQueryResponderTests: XCTestCase {
  private let colors = TerminalColors(
    foreground: .init(red: 0xFFFF, green: 0xEEEE, blue: 0xDDDD),
    background: .init(red: 0x0000, green: 0x1111, blue: 0x2222))

  private func bytes(_ text: String) -> Data { Data(text.utf8) }
  private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

  /// The exact bytes codex 0.157.1 writes first (captured from a live PTY).
  func testAnswersCodexStartupColorQueriesInOrderWithTheSameTerminator() {
    var responder = TerminalColorQueryResponder(colors: colors)
    let reply = responder.replies(to: bytes("\u{1B}[?2004h\u{1B}]10;?\u{1B}\\\u{1B}]11;?\u{1B}\\\u{1B}[6n\u{1B}[c"))
    XCTAssertEqual(
      text(reply),
      "\u{1B}]10;rgb:ffff/eeee/dddd\u{1B}\\\u{1B}]11;rgb:0000/1111/2222\u{1B}\\")
  }

  func testBellTerminatedQueryIsAnsweredWithBell() {
    var responder = TerminalColorQueryResponder(colors: colors)
    XCTAssertEqual(text(responder.replies(to: bytes("\u{1B}]11;?\u{07}"))), "\u{1B}]11;rgb:0000/1111/2222\u{07}")
  }

  func testQuerySplitAcrossReadsIsAnsweredOnce() {
    var responder = TerminalColorQueryResponder(colors: colors)
    XCTAssertEqual(responder.replies(to: bytes("hello \u{1B}]1")), Data())
    XCTAssertEqual(responder.replies(to: bytes("1;")), Data())
    XCTAssertEqual(responder.replies(to: bytes("?\u{1B}")), Data())
    XCTAssertEqual(text(responder.replies(to: bytes("\\world"))), "\u{1B}]11;rgb:0000/1111/2222\u{1B}\\")
    XCTAssertEqual(responder.replies(to: bytes("more output")), Data())
  }

  /// Setting a color, other OSC codes (titles, hyperlinks, clipboard), and plain text get no answer.
  func testNonQueriesAreNotAnswered() {
    var responder = TerminalColorQueryResponder(colors: colors)
    let output = [
      "\u{1B}]11;rgb:1234/5678/9abc\u{1B}\\",
      "\u{1B}]0;title ?\u{07}",
      "\u{1B}]110;?\u{07}",
      "\u{1B}]8;;https://example.com/?\u{1B}\\link\u{1B}]8;;\u{1B}\\",
      "\u{1B}]52;c;?\u{07}",
      "]11;?\u{07} plain text that looks like a query",
      "\u{1B}[11;?m",
    ].joined()
    XCTAssertEqual(responder.replies(to: bytes(output)), Data())
  }

  /// An ESC inside an OSC that is not the start of ST aborts it; a fresh OSC right after still counts.
  func testAbortedOSCDoesNotSwallowTheNextQuery() {
    var responder = TerminalColorQueryResponder(colors: colors)
    XCTAssertEqual(
      text(responder.replies(to: bytes("\u{1B}]11;\u{1B}[0m\u{1B}]10;?\u{07}"))),
      "\u{1B}]10;rgb:ffff/eeee/dddd\u{07}")
  }

  /// A long OSC (e.g. a clipboard write) is never collected in full — only enough to rule it out.
  func testLongOSCIsDroppedWithoutAnswer() {
    var responder = TerminalColorQueryResponder(colors: colors)
    let long = "\u{1B}]11;" + String(repeating: "A", count: 100_000) + "?\u{07}"
    XCTAssertEqual(responder.replies(to: bytes(long)), Data())
    XCTAssertEqual(text(responder.replies(to: bytes("\u{1B}]11;?\u{07}"))), "\u{1B}]11;rgb:0000/1111/2222\u{07}")
  }

  func testColorsFromUnitComponentsRoundToSixteenBits() {
    XCTAssertEqual(TerminalColors.component16(unit: 1), 0xFFFF)
    XCTAssertEqual(TerminalColors.component16(unit: 0), 0)
    XCTAssertEqual(TerminalColors.component16(unit: 0.5), 0x8000)
    XCTAssertEqual(TerminalColors.component16(unit: 2), 0xFFFF)
    XCTAssertEqual(TerminalColors.component16(unit: -1), 0)
  }
}
