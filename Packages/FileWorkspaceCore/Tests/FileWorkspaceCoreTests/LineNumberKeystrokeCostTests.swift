import AppKit
import XCTest

@testable import FileWorkspaceCore

/// What one keystroke costs the gutter, counted in lines scanned rather than timed. Review
/// 2026-09-29: every line lookup scanned from the top of the file, and one keystroke did several
/// (the edit, the current line, the gutter width, then the same again from `updateNSView`) —
/// about 17 ms near line 100k. The ruler's line index must follow each edit locally and stay in
/// step with the text through every kind of edit.
@MainActor
final class LineNumberKeystrokeCostTests: XCTestCase {
  private let lineCount = 5_000
  private var harness: GutterHarness!

  override func setUp() async throws {
    harness = GutterHarness(text: GutterHarness.numberedLines(lineCount))
  }

  override func tearDown() async throws {
    harness = nil
  }

  private var ruler: LineNumberRulerView { harness.ruler }

  private func assertIndexMatchesText(
    _ context: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let fresh = LineStartIndex(harness.textView.string as NSString)
    XCTAssertEqual(ruler.lineIndex.starts, fresh.starts, context, file: file, line: line)
  }

  func testOneKeystrokeDeepInABigFileScansAHandfulOfLines() {
    harness.scroll(toY: harness.containerTop + 3_990 * harness.lineHeight)
    let scanned = ruler.lineIndex.linesScanned

    // One keystroke, as the editor handles it: the edit lands, `textDidChange` refreshes the gutter
    // width and current line, then `updateNSView` does both again and the gutter redraws.
    harness.type("Z", atStartOfLine: 4_000)
    ruler.updateCurrentLine(from: harness.textView)
    ruler.invalidateLineNumbers()
    ruler.updateCurrentLine(from: harness.textView)
    _ = harness.visibleLabels()

    XCTAssertEqual(ruler.currentLine, 4_000)
    XCTAssertLessThanOrEqual(
      ruler.lineIndex.linesScanned - scanned, 10, "a keystroke must not scan the whole file")
  }

  func testTheIndexFollowsTypingPastingAndUndo() throws {
    harness.type("Z", atStartOfLine: 10)
    assertIndexMatchesText("after typing")
    harness.type("a\r\nb\rc\u{2028}d\n", atStartOfLine: 20)
    assertIndexMatchesText("after pasting mixed terminators")

    let undoManager = try XCTUnwrap(harness.textView.undoManager)
    undoManager.groupsByEvent = false
    undoManager.beginUndoGrouping()
    harness.type("x\ny\n", atStartOfLine: 30)
    undoManager.endUndoGrouping()
    undoManager.undo()
    harness.settle()
    assertIndexMatchesText("after undo")
  }

  func testTheIndexFollowsAnEditThatKeepsTheLength() {
    // Replace one character with a newline: the text is exactly as long as before, so only the
    // edit itself — not a length check — can tell the index that line 50 split in two.
    let offset = GoToLine.offset(forLine: 50, in: harness.textView.string) + 2
    harness.textView.insertText("\n", replacementRange: NSRange(location: offset, length: 1))
    harness.settle()
    assertIndexMatchesText("after a same-length edit")
    XCTAssertEqual(ruler.lineIndex.lineCount, lineCount + 2)
  }

  func testTheIndexFollowsAReload() {
    harness.reload("one\r\ntwo\rthree\u{2029}four")
    assertIndexMatchesText("after a reload")
    XCTAssertEqual(ruler.lineIndex.lineCount, 4)
  }

  func testAttributeOnlyEditsDoNotRescan() {
    let scanned = ruler.lineIndex.linesScanned
    let storage = harness.textView.textStorage!
    storage.addAttribute(
      .foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: storage.length))
    XCTAssertEqual(ruler.lineIndex.linesScanned, scanned, "syntax highlighting changes no lines")
  }
}
