import AppKit
import XCTest

@testable import FileWorkspaceCore

/// The gutter emphasizes the caret's own line. Found 2026-09-29 while replacing the linear line scan:
/// the scan counted every line starting BEFORE the caret, so a caret anywhere but column 0 lit the
/// number one row below it.
@MainActor
final class LineNumberCurrentLineTests: XCTestCase {
  private var harness: GutterHarness!

  override func setUp() async throws {
    harness = GutterHarness(text: GutterHarness.numberedLines(20))
  }

  override func tearDown() async throws {
    harness = nil
  }

  private func placeCaret(line: Int, column: Int) {
    let offset = GoToLine.offset(forLine: line, in: harness.textView.string) + column
    harness.textView.setSelectedRange(NSRange(location: offset, length: 0))
    harness.ruler.updateCurrentLine(from: harness.textView)
  }

  func testACaretMidLineEmphasizesItsOwnLine() {
    placeCaret(line: 7, column: 3)
    XCTAssertEqual(harness.ruler.currentLine, 7)
  }

  func testACaretAtTheEndOfALineEmphasizesThatLine() {
    placeCaret(line: 7, column: ("line 7" as NSString).length)
    XCTAssertEqual(harness.ruler.currentLine, 7)
  }

  func testACaretAtALineStartEmphasizesThatLine() {
    placeCaret(line: 7, column: 0)
    XCTAssertEqual(harness.ruler.currentLine, 7)
  }

  func testACaretOnTheEmptyFinalLineEmphasizesIt() {
    placeCaret(line: 21, column: 0)
    XCTAssertEqual(harness.ruler.currentLine, 21)
  }
}
