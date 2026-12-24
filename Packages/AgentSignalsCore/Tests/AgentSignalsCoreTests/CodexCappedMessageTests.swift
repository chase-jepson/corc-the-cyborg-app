import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX8h, the review's HIGH: the request was fixed, and a real message wasn't. In a short, narrow Codex pane the box scrolls, and a message's rows hold an empty row: its frame's own, a paragraph's, or one after a row that fills the width. The
/// reader stopped at it, so a message's Enter never went, its text stayed in the box, and every automatic write held until the owner acted. Real 0.166.0 frames (`codex/cx8h-message-box-screens.txt`), the real reader, the real words Corc pastes.
final class CodexCappedMessageTests: XCTestCase {
  static let path = "codex/cx8h-message-box-screens.txt"
  private static let id = "9f3a1c7e"
  private static let bodyNonce = "b1c2d3e4f5a60718"
  private static let requestNonce = "1a2b3c4d5e6f7a8b"
  private static let title = "Run sleep command"
  private static let build = "The build passed on the second try after the fixture moved."
  private static let bodies = [
    "short": "PONG please.",
    "para": "Step 2 is done. The count is 1582.\n\nThe next step is step 3. Say so when you start it.",
    "collapsed": Array(repeating: build, count: 20).joined(separator: " "),
  ]

  private func frames() throws -> [String: PaneScreen] { try CodexScreenFixture.screens(in: Self.path) }

  private func frame(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: Self.path, file: file, line: line)
  }

  /// The write as Corc makes it, from the real builders.
  private func injection(_ body: String) throws -> PromptInjection {
    let line = try LegacyWords.preface(id: Self.id, sender: "corc·personal").get()
    let framed = try LegacyWords.framing(try PromptSanitizer.sanitizeBody(body).get(), nonce: Self.bodyNonce).get()
    return try PromptInjection.make(line: line, body: framed).get()
  }

  /// All this write pasted, as the pane keeps it.
  private func kept(_ name: String) throws -> String {
    let write = try injection(try XCTUnwrap(Self.bodies[name]))
    return MonitorInjectionPane.drawn(ofPaste: write.lineWrite) + MonitorInjectionPane.drawn(ofPaste: try XCTUnwrap(write.bodyWrite))
  }

  private func read(_ screen: PaneScreen, text: String?, start: String? = "CommandOS") -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: Self.title, ownWriteStart: start, ownWriteText: text)
  }

  /// The frames whose names start with `prefix` and a size: `side-short` isn't `short`.
  private func named(_ prefix: String, in all: [String: PaneScreen]) -> [(String, PaneScreen)] {
    all.filter { $0.key.hasPrefix(prefix + "-") && $0.key.dropFirst(prefix.count + 1).first?.isNumber == true }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
  }

  // MARK: The sweep

  /// ⟲ Mutant: the box's rows stop at the first empty row, as they did. Each message at each short, narrow size reads as main, on the real words.
  func testEveryMessageFrameReadsAsMain() throws {
    let all = try frames()
    for body in ["short", "para", "collapsed"] {
      let shown = named(body, in: all)
      XCTAssertEqual(shown.count, 12, body)
      let text = try kept(body)
      for (name, screen) in shown { XCTAssertEqual(read(screen, text: text), .mainConversation, name) }
    }
  }

  /// ⟲ The preface alone, before the body goes: the look between the two pastes.
  func testTheLineAloneReadsAsMain() throws {
    let write = try injection("x")
    let text = MonitorInjectionPane.drawn(ofPaste: write.lineWrite)
    let shown = named("line", in: try frames())
    XCTAssertEqual(shown.count, 12)
    for (name, screen) in shown { XCTAssertEqual(read(screen, text: text), .mainConversation, name) }
  }

  /// ⟲ The handoff request stays as it was, on the same rule.
  func testEveryRequestFrameReadsAsMain() throws {
    let shown = named("request", in: try frames())
    XCTAssertEqual(shown.count, 27)
    let text = LegacyWords.request(nonce: Self.requestNonce)
    for (name, screen) in shown { XCTAssertEqual(read(screen, text: text), .mainConversation, name) }
  }

  /// ⟲ Mutant: no `/side` guard in the box's proof. The guard this whole rule stands on: the very same pastes in a `/side` box never read as main, at any size, with its hint or with Codex's queue hint in that hint's place.
  func testASideConversationHoldingTheSameTextNeverReadsAsMain() throws {
    let all = try frames()
    let request = LegacyWords.request(nonce: Self.requestNonce)
    let sets = [("side-short", try kept("short")), ("side-para", try kept("para")), ("side-collapsed", try kept("collapsed")), ("side-request", request)]
    for (prefix, text) in sets {
      let shown = named(prefix, in: all)
      XCTAssertGreaterThanOrEqual(shown.count, 12, prefix)
      for (name, screen) in shown {
        XCTAssertNotEqual(read(screen, text: text), .mainConversation, name)
        let queue = screen.replacing([screen.rows.count - 1: "  tab to queue message"])
        XCTAssertNotEqual(read(queue, text: text), .mainConversation, "\(name), the queue hint")
      }
    }
  }

  /// ⟲ The same rows with no first byte of Corc's: an owner's draft holds, at every size where the row is cut.
  func testTheSameRowsWithNoWriteOfCorcsHold() throws {
    let all = try frames()
    for body in ["short", "para", "collapsed"] {
      let text = try kept(body)
      for (name, screen) in named(body, in: all) where screen.rows[screen.rows.count - 2].contains("…") {
        XCTAssertEqual(read(screen, text: nil, start: nil), .cannotTell(.statusLineCut), "\(name), nothing went in")
        XCTAssertEqual(read(screen, text: text, start: nil), .cannotTell(.statusLineCut), "\(name), no first byte")
      }
    }
  }

  // MARK: Codex's queue hint

  /// ⟲ Mutant: the first word's rule doesn't ask the queue hint. Real draw: a turn runs in a `/side` conversation, a message is in its box, and at 40 to 65 columns the queue hint pushes `/side`'s hint off. The first row starts with the write's first word, and nothing else on screen tells it from main. It never reads as main, at any width.
  func testASideBoxWithItsHintPushedOffNeverReadsAsMain() throws {
    let text = try kept("short")
    let shown = named("side-queue", in: try frames())
    XCTAssertEqual(shown.count, 8)
    for (name, screen) in shown {
      XCTAssertTrue(screen.rows[screen.rows.count - 1].contains(CodexScreenReader.queueHint), name)
      XCTAssertTrue(screen.rows.contains { $0.hasPrefix("› CommandOS message") }, "\(name): the write's first word is in view")
      XCTAssertNotEqual(read(screen, text: text), .mainConversation, name)
    }
    for width in [40, 58, 65] {
      let pushedOff = try frame("side-queue-\(width)x30")
      XCTAssertFalse(pushedOff.rows[pushedOff.rows.count - 1].contains(CodexScreenReader.sideHint), "\(width): only the queue hint shows")
      XCTAssertEqual(read(pushedOff, text: text), .cannotTell(.statusLineCut), "\(width)")
    }
  }

  /// ⟲ The cost, and the safe direction: main's box with a turn running holds too on a cut row, the same frames but for the conversation. A whole row still reads main on its own name, so nothing changes at a width with room. Main's own turn holds a write in any case.
  func testMainsBoxWithTheQueueHintHoldsOnACutRow() throws {
    let text = try kept("short")
    for width in [40, 58, 65, 72, 80, 87] {
      XCTAssertEqual(read(try frame("queue-\(width)x30"), text: text), .cannotTell(.statusLineCut), "\(width)")
    }
    for width in [100, 120] {
      XCTAssertEqual(read(try frame("queue-\(width)x30"), text: text), .mainConversation, "\(width)")
    }
  }

  // MARK: The reported frames

  /// ⟲ The report's size: a one-line message at 58x19 has an empty row in view, and two paragraphs have two. Rows past them count.
  func testRowsPastAnEmptyRowCount() throws {
    let short = try frame("short-58x19")
    XCTAssertTrue(short.rows[8].hasSuffix("↑"), "the box scrolled")
    XCTAssertEqual(short.rows[13], "", "the frame's own empty row")
    XCTAssertEqual(read(short, text: try kept("short")), .mainConversation)
    let para = try frame("para-58x19")
    XCTAssertEqual(para.rows[11], "")
    XCTAssertEqual(para.rows[13], "", "the paragraph's")
    XCTAssertEqual(read(para, text: try kept("para")), .mainConversation)
  }

  /// ⟲ Mutant: empty rows taken out of what's compared, or rows past them dropped. A row past an empty row must still be the write's: another body in the same frame holds.
  func testARowPastAnEmptyRowMustBeThisWrites() throws {
    let short = try frame("short-58x19")
    XCTAssertEqual(read(short, text: try kept("para")), .cannotTell(.statusLineCut))
    let changed = short.replacing([14: "  PONG never."])
    XCTAssertEqual(read(changed, text: try kept("short")), .cannotTell(.statusLineCut))
  }

  // MARK: A collapsed body

  /// ⟲ Mutant: the pane keeps a collapsed body's text. Past 1,000 characters Codex draws its placeholder, and that proves the write: `kept` holds it, with the count of what went in.
  func testACollapsedBodyProvesTheWrite() throws {
    let text = try kept("collapsed")
    let write = try injection(try XCTUnwrap(Self.bodies["collapsed"]))
    let count = try XCTUnwrap(write.body).text.unicodeScalars.count
    XCTAssertGreaterThan(count, PromptInjection.codexInlinePasteLimit)
    XCTAssertTrue(text.hasSuffix("9f3a1c7e.[Pasted Content \(count) chars]"), text)
    XCTAssertFalse(text.contains(Self.build))
    let shown = try frame("collapsed-58x13")
    XCTAssertEqual(shown.rows[9], "  9f3a1c7e.[Pasted Content \(count) chars]")
    XCTAssertEqual(read(shown, text: text), .mainConversation)
  }

  /// ⟲ Mutant: the count not read. Another paste's placeholder, the body's text, or another message's line in front of it: each holds.
  func testAPlaceholderThatIsntThisBodysHolds() throws {
    let shown = try frame("collapsed-58x13")
    let text = try kept("collapsed")
    let write = try injection(try XCTUnwrap(Self.bodies["collapsed"]))
    let count = try XCTUnwrap(write.body).text.unicodeScalars.count
    let other = text.replacingOccurrences(of: "\(count) chars", with: "\(count + 1) chars")
    XCTAssertEqual(read(shown, text: other), .cannotTell(.statusLineCut), "another count")
    let whole = write.line.text + (try XCTUnwrap(write.body).text)
    XCTAssertEqual(read(shown, text: whole), .cannotTell(.statusLineCut), "the body's text")
    XCTAssertEqual(read(shown, text: text.replacingOccurrences(of: Self.id, with: "ffffffff")), .cannotTell(.statusLineCut), "another message")
  }

  /// ⟲ Mutant: the limit off by one, or the count in characters. Inline to 1,000, as Codex draws it (R6): over it the placeholder, by Unicode scalars, with the markers off.
  func testWhatTheBoxDrawsForAPaste() {
    let paste = { (text: String) in PromptInjection.pasteStart + Data(text.utf8) + PromptInjection.pasteEnd }
    let inline = String(repeating: "a", count: 1000)
    XCTAssertEqual(MonitorInjectionPane.drawn(ofPaste: paste(inline)), inline)
    let over = inline + "b"
    XCTAssertEqual(MonitorInjectionPane.drawn(ofPaste: paste(over)), "[Pasted Content 1001 chars]")
    let marks = String(repeating: "e\u{301}", count: 501)
    XCTAssertEqual(marks.count, 501)
    XCTAssertEqual(MonitorInjectionPane.drawn(ofPaste: paste(marks)), "[Pasted Content 1002 chars]")
  }

  // MARK: A row that fills the width

  /// ⟲ Mutant: the caret only on the last row. Where the last row fills the box's width, Codex puts the caret at the start of the next row: a one-line message at 39 columns, a collapsed body at 30. Found on these frames: the reviewer's sweep had even widths.
  func testAFullLastRowsCaretIsOnTheNextRow() throws {
    let cases = [("short-39x13", "short"), ("collapsed-30x13", "collapsed")]
    for (name, body) in cases {
      let shown = try frame(name)
      XCTAssertEqual(shown.rows[shown.cursorRow], "", name)
      XCTAssertEqual(shown.cursorColumn, 2, name)
      XCTAssertEqual(read(shown, text: try kept(body)), .mainConversation, name)
    }
  }

  /// ⟲ Mutants: the fullness not asked, the next row not asked, the column not asked. The caret anywhere else holds. A last row that doesn't fill the width keeps the caret on itself.
  func testACaretThatIsntRightAfterTheTextHolds() throws {
    let full = try frame("short-39x13")
    let text = try kept("short")
    let moved = { (row: Int, column: Int) in
      PaneScreen(rows: full.rows, cursorRow: row, cursorColumn: column, isCursorVisible: true, isAlternateScreen: true)
    }
    XCTAssertEqual(read(moved(full.cursorRow, 3), text: text), .cannotTell(.statusLineCut), "another column")
    XCTAssertEqual(read(moved(full.cursorRow - 1, 2), text: text), .cannotTell(.statusLineCut), "inside the last row")
    XCTAssertEqual(read(moved(full.cursorRow - 2, 2), text: text), .cannotTell(.statusLineCut), "a row above it, at the same column")
    // One character less: the same rows, the last no longer fills the width, and the caret on the next row says something else went in.
    let short = try frame("collapsed-30x13")
    let notFull = short.replacing([8: "  [Pasted Content 130 chars]"])
    let shorterText = try kept("collapsed").replacingOccurrences(of: "1303 chars", with: "130 chars")
    XCTAssertEqual(read(notFull, text: shorterText), .cannotTell(.statusLineCut), "a row that doesn't fill the width")
  }
}
