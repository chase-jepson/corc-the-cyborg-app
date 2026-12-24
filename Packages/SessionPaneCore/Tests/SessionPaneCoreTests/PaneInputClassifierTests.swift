import Foundation
import XCTest

@testable import SessionPaneCore

/// The keystroke tap (core-three I1b #2, A10): only the user's own keys, pastes and Enters are input.
/// The byte shapes are what SwiftTerm 1.18.0 sends (`SwiftTermContract` pins them on a real view).
final class PaneInputClassifierTests: XCTestCase {
  private func kinds(_ writes: [String]) -> [PaneInputKind] {
    var classifier = PaneInputClassifier()
    return writes.map { classifier.classify(Data($0.utf8)) }
  }

  /// Every typed key is user input. lane-rsafe splits them: text and the keys that only erase it (Backspace,
  /// forward Delete) are text keys; Ctrl-C, Esc, Meta-b, the arrows, Shift-Tab and Ctrl-J are other keys.
  func testTypedTextAndEditingKeysAreKeys() {
    let found = kinds(["a", "é", "\u{7F}", "\u{03}", "\u{1B}", "\u{1B}b", "\u{1B}[A", "\u{1B}OB", "\u{1B}[3~", "\u{1B}[Z", "\n"])
    XCTAssertEqual(found, [.textKey, .textKey, .textKey, .key, .key, .key, .key, .key, .textKey, .key, .key])
    XCTAssertTrue(found.allSatisfy(\.isUserInput))
  }

  /// ⟲ lane-rsafe (review-rsafe MUST-1): only text, a paste, and the keys that only erase text are text edits — what
  /// a look at an empty input box can show undone. Esc, the arrows, Tab, Shift-Tab, function keys, Ctrl-C, Ctrl-S
  /// and every other control or Meta key may pick, toggle or rewind what no box shows: never text.
  func testOnlyTextAndEraseKeysAreTextEdits() {
    let text = ["x", "é", "日本", "hello world", "\u{7F}", "\u{08}", "\u{15}", "\u{17}", "\u{1B}\u{7F}", "\u{1B}[3~"]
    XCTAssertEqual(kinds(text), Array(repeating: .textKey, count: text.count))
    let other = [
      "\u{1B}[D", "\u{1B}[B", "\u{1B}OD", "\u{1B}OB", "\u{1B}[A", "\u{1B}[C", "\t", "\u{1B}[Z", "\u{1B}", "\u{13}", "\u{03}",
      "\u{0F}", "\u{12}", "\u{1B}b", "\u{1B}\r", "\n", "a\r", "a\tb", "\u{1B}OP", "\u{1B}[15~", "\u{1B}[3;5~", "\u{1B}[119;5u",
      "\u{1B}[127u", "\u{1B}[H", "\u{1B}[5~", "\u{F702}", "\u{85}",
    ]
    let found = kinds(other)
    XCTAssertEqual(found, Array(repeating: .key, count: other.count), "\(zip(other, found).filter { $0.1 != .key })")
    var classifier = PaneInputClassifier()
    let pasted = ["\u{1B}[200~", "pasted\rtext", "\u{1B}[201~"].map { classifier.classify(Data($0.utf8)) }
    XCTAssertEqual(pasted.map(\.isTextEdit), [false, true, false])
    XCTAssertTrue(PaneInputKind.textKey.isTextEdit)
    XCTAssertFalse([PaneInputKind.key, .enter, .pasteEdge, .keyRelease, .mouse, .focus, .terminalReply].contains(where: \.isTextEdit))
  }

  /// ⟲ A Return on its own is an Enter; Option-Return and Ctrl-J add a line, so they are keys.
  func testOnlyABareReturnIsAnEnter() {
    XCTAssertEqual(kinds(["\r", "\u{1B}\r", "\n", "a\r"]), [.enter, .key, .key, .key])
  }

  /// ⟲ SwiftTerm pastes as three writes: a line break in the text is paste text, never an Enter, and
  /// the next Return after the paste is an Enter again.
  func testAPastedLineBreakIsPasteTextNotAnEnter() {
    XCTAssertEqual(
      kinds(["\u{1B}[200~", "line one\rline two\n", "\u{1B}[201~", "\r"]), [.pasteEdge, .paste, .pasteEdge, .enter])
  }

  func testAPasteInOneWriteIsPasteText() {
    XCTAssertEqual(kinds(["\u{1B}[200~hi\r\u{1B}[201~", "\u{1B}[200~\u{1B}[201~", "\r"]), [.paste, .pasteEdge, .enter])
  }

  /// ⟲ The terminal's own writes are not input (A10): focus, mouse, and query answers.
  func testFocusMouseAndQueryAnswersAreNotUserInput() {
    let writes = [
      "\u{1B}[I", "\u{1B}[O",
      "\u{1B}[<0;12;5M", "\u{1B}[<35;40;9m", "\u{1B}[M !!", "\u{1B}[32;12;5M",
      "\u{1B}[12;40R", "\u{1B}[?1;2c", "\u{1B}[>0;276;0c", "\u{1B}[?2004;1$y", "\u{1B}[?0u", "\u{1B}[8;24;80t",
      "\u{1B}]11;rgb:1e1e/1e1e/1e1e\u{07}", "\u{1B}]10;rgb:ffff/ffff/ffff\u{1B}\\", "\u{1B}P1$r0m\u{1B}\\",
    ]
    let found = kinds(writes)
    XCTAssertEqual(found[0...1], [.focus, .focus])
    XCTAssertEqual(found[2...5], [.mouse, .mouse, .mouse, .mouse])
    XCTAssertEqual(Array(found[6...]), Array(repeating: .terminalReply, count: writes.count - 6))
    XCTAssertTrue(found.allSatisfy { !$0.isUserInput })
  }

  /// Codex turns on kitty keyboard flags 7 (`CSI > 7 u`): keys come as `CSI … u`, and releases are
  /// reported too. A release is not new input; a press of Return with no modifier is an Enter.
  func testKittyKeysEntersAndReleases() {
    XCTAssertEqual(
      kinds(["\u{1B}[97u", "\u{1B}[119;5u", "\u{1B}[13u", "\u{1B}[13;1u", "\u{1B}[13;2u", "\u{1B}[13;1:3u", "\u{1B}[97;1:3u"]),
      [.key, .key, .enter, .enter, .key, .keyRelease, .keyRelease])
  }

  // MARK: review-i1b B6 — a key the user typed never passes the input lock as a terminal reply

  /// ⟲ (B6) After S8C1T (`ESC SP G`) a terminal sends its answers, mouse and focus reports with 8-bit C1
  /// controls (`0x9B` for `ESC [`, `0x90` DCS, `0x9D` OSC): each reads as its 7-bit form, never as a
  /// typed key. UTF-8 text never starts with such a byte, so typed text stays a key.
  func testEightBitAnswersReadAsTheirSevenBitForms() {
    let c1 = { (lead: UInt8, rest: String) in Data([lead]) + Data(rest.utf8) }
    var classifier = PaneInputClassifier()
    let found = [
      c1(0x9B, "12;40R"), c1(0x9B, "?1;2c"), c1(0x9B, "?2004;1$y"), c1(0x90, "1$r0m\u{1B}\\"),
      c1(0x9D, "11;rgb:1e1e/1e1e/1e1e\u{07}"), c1(0x9B, "<0;12;5M"), c1(0x9B, "I"), c1(0x9B, "O"),
    ].map { classifier.classify($0) }
    XCTAssertEqual(found, Array(repeating: .terminalReply, count: 5) + [.mouse, .focus, .focus])
    XCTAssertEqual(kinds(["é", "€", "日本"]), [.textKey, .textKey, .textKey])
  }

  /// A DECSET 1005 mouse report as SwiftTerm writes it: `ESC [ M`, then each value one byte below 127,
  /// else two (`0xC0 | v >> 6`, `0x80 | v & 0x3F`).
  private func utf8Mouse(_ values: [Int]) -> Data {
    var bytes: [UInt8] = [0x1B, 0x5B, 0x4D]
    for value in values {
      if value < 127 {
        bytes.append(UInt8(value))
      } else {
        bytes += [0xC0 | UInt8(value >> 6), 0x80 | UInt8(value & 0x3F)]
      }
    }
    return Data(bytes)
  }

  /// ⟲ (B6) DECSET 1005 writes a mouse report's values as UTF-8, two bytes each past 94, so a click far
  /// right or low is longer than X10's six bytes. It is still the mouse, which the input lock drops.
  func testAUTF8MouseReportIsTheMouse() {
    var classifier = PaneInputClassifier()
    let reports = [utf8Mouse([32, 128, 40]), utf8Mouse([35, 200, 300]), utf8Mouse([32, 2000, 1500]), utf8Mouse([32, 40, 41])]
    XCTAssertEqual(reports.map { classifier.classify($0) }, Array(repeating: .mouse, count: reports.count))
    var router = PaneInputRouter()
    router.setLocked(true)
    XCTAssertEqual(router.route(utf8Mouse([32, 128, 40])), .dropLocked(.mouse))
  }

  /// ⟲ (B6) F1–F4 are keys: `ESC O P` … `ESC O S`, and the kitty form Codex's keyboard flags bring
  /// (`CSI P`, `CSI 1;2Q`, `CSI 1;5S`; F3 is `CSI 13~` there, so it never reads as a cursor answer). A
  /// release is not a press. `CSI 1;2R` stays the cursor-position answer.
  func testFunctionKeysAreKeys() {
    XCTAssertEqual(
      kinds(["\u{1B}OP", "\u{1B}OQ", "\u{1B}OR", "\u{1B}OS", "\u{1B}[P", "\u{1B}[1;2Q", "\u{1B}[13~", "\u{1B}[1;5S"]),
      Array(repeating: .key, count: 8))
    XCTAssertEqual(kinds(["\u{1B}[1;2:3P", "\u{1B}[1;1:3A", "\u{1B}[13;1:3~"]), [.keyRelease, .keyRelease, .keyRelease])
    XCTAssertEqual(kinds(["\u{1B}[1;2R", "\u{1B}[1;2:2P"]), [.terminalReply, .key])
  }

  /// ⟲ (B6) A paste's start with no end holds the paste open for its text only: a later write that is not
  /// its end means the end never came, so a cursor answer or a focus report after it is what it is,
  /// never paste text (nor dropped as one by the lock).
  func testAPasteWithNoEndEndsAfterItsText() {
    XCTAssertEqual(
      kinds(["\u{1B}[200~", "pasted", "\u{1B}[12;40R", "\u{1B}[I", "a"]), [.pasteEdge, .paste, .terminalReply, .focus, .textKey])
    XCTAssertEqual(kinds(["\u{1B}[200~pasted", "\u{1B}[O", "\r"]), [.paste, .focus, .enter])
    XCTAssertEqual(kinds(["\u{1B}[200~", "one\rtwo", "\u{1B}[201~", "\r"]), [.pasteEdge, .paste, .pasteEdge, .enter])
  }

  /// ⟲ The lock drops what the user does, never what the CLI may be waiting for.
  func testTheInputLockDropsUserInputButNotFocusOrReplies() {
    let dropped: [PaneInputKind] = [.textKey, .key, .enter, .paste, .pasteEdge, .keyRelease, .mouse]
    XCTAssertTrue(dropped.allSatisfy(\.isDroppedByInputLock))
    XCTAssertFalse(PaneInputKind.focus.isDroppedByInputLock)
    XCTAssertFalse(PaneInputKind.terminalReply.isDroppedByInputLock)
  }
}

/// review-i1b round 2, N4: a user paste goes to the PTY as one write.
final class PaneWriteCoalescerTests: XCTestCase {
  private let start = Data("\u{1B}[200~".utf8)
  private let end = Data("\u{1B}[201~".utf8)

  /// ⟲ SwiftTerm's three paste writes become one; a key before and after goes out at once.
  func testAPastesThreeWritesBecomeOne() {
    var classifier = PaneInputClassifier()
    var coalescer = PaneWriteCoalescer()
    var out: [Data] = []
    for bytes in [Data("a".utf8), start, Data("one\ntwo".utf8), end, Data("b".utf8)] {
      let kind = classifier.classify(bytes)
      if let write = coalescer.take(bytes, kind: kind, isInPasteAfter: classifier.isInPaste) { out.append(write) }
    }
    XCTAssertEqual(out, [Data("a".utf8), start + Data("one\ntwo".utf8) + end, Data("b".utf8)])
  }

  /// ⟲ A paste whose end never came is let out at the end of the turn, never held back longer.
  func testAPasteWithNoEndIsFlushed() {
    var coalescer = PaneWriteCoalescer()
    XCTAssertNil(coalescer.take(start, kind: .pasteEdge, isInPasteAfter: true))
    XCTAssertNil(coalescer.take(Data("text".utf8), kind: .paste, isInPasteAfter: true))
    XCTAssertEqual(coalescer.flush(), start + Data("text".utf8))
    XCTAssertNil(coalescer.flush())
  }

  /// ⟲ A terminal's reply to a query goes out at once and never lands inside an open paste, held or not.
  func testATerminalReplyIsNeverHeldInsideAPaste() {
    var coalescer = PaneWriteCoalescer()
    let reply = Data("\u{1B}[0n".utf8)
    XCTAssertNil(coalescer.take(start, kind: .pasteEdge, isInPasteAfter: true))
    XCTAssertEqual(coalescer.take(reply, kind: .terminalReply, isInPasteAfter: true), reply)
    XCTAssertEqual(coalescer.take(end, kind: .pasteEdge, isInPasteAfter: false), start + end)
    XCTAssertEqual(coalescer.take(reply, kind: .terminalReply, isInPasteAfter: false), reply)
    XCTAssertFalse(coalescer.isHolding)
  }
}
