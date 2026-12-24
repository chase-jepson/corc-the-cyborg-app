import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Headed QA 2026-09-29: wheel down ~10 lines, type one character, and the gutter reset to line 1,
/// about half a line off, and stayed there through further scrolling. The ruler drew its labels at
/// text-view y without converting into its own (unscrolled) coordinates, so any full redraw painted
/// line 1 at the top whatever the scroll position. These pin that every redraw — after scrolling,
/// typing, pasting, undo, or a reload — numbers the lines actually on screen, at their own y.
@MainActor
final class LineNumberRulerScrollTests: XCTestCase {
  private var harness: GutterHarness!

  override func setUp() async throws {
    harness = GutterHarness(text: GutterHarness.numberedLines(200))
  }

  override func tearDown() async throws {
    harness = nil
  }

  /// Scrolls so line `line`'s top sits `past` points above the gutter's top edge.
  private func scroll(toLine line: Int, past: CGFloat = 0) {
    harness.scroll(
      toY: harness.containerTop + CGFloat(line - 1) * harness.lineHeight + past)
  }

  private func assertFirstFullyVisible(
    _ number: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let label = harness.firstFullyVisibleLabel() else {
      return XCTFail("the gutter drew no labels", file: file, line: line)
    }
    XCTAssertEqual(label.number, number, "first fully visible line number", file: file, line: line)
    XCTAssertEqual(
      label.lineTop, harness.expectedTop(ofLine: number), accuracy: 0.5,
      "line \(number)'s label must sit at that line's own y", file: file, line: line)
  }

  func testAfterAWheelScrollTheGutterStartsAtTheTopVisibleLine() {
    scroll(toLine: 11)
    XCTAssertGreaterThan(harness.scrollY, 0, "precondition: the document actually scrolled")
    assertFirstFullyVisible(11)
  }

  func testTypingOneCharacterAfterScrollingKeepsTheGutterOnTheScrolledLines() {
    scroll(toLine: 11, past: 5)
    let scrolledTo = harness.scrollY
    harness.type("Z", atStartOfLine: 14)
    XCTAssertEqual(harness.scrollY, scrolledTo, "precondition: typing did not move the view")
    assertFirstFullyVisible(12)
  }

  func testPastingLinesAfterScrollingRenumbersFromTheTopVisibleLine() {
    scroll(toLine: 21)
    harness.type("a\nb\nc\n", atStartOfLine: 24)
    assertFirstFullyVisible(21)
    let numbers = harness.visibleLabels().map(\.number)
    XCTAssertEqual(numbers, Array(numbers[0]...numbers[numbers.count - 1]), "no gaps or repeats")
  }

  func testUndoAfterScrollingKeepsTheGutterOnTheScrolledLines() throws {
    let undoManager = try XCTUnwrap(harness.textView.undoManager)
    undoManager.groupsByEvent = false
    scroll(toLine: 31, past: 3)
    undoManager.beginUndoGrouping()
    harness.type("Z\n", atStartOfLine: 33)
    undoManager.endUndoGrouping()
    undoManager.undo()
    harness.settle()
    XCTAssertFalse(harness.textView.string.contains("Z"), "precondition: the edit was undone")
    assertFirstFullyVisible(32)
  }

  func testAFileReloadAfterScrollingKeepsTheGutterOnTheScrolledLines() {
    scroll(toLine: 41)
    harness.reload(GutterHarness.numberedLines(200).replacingOccurrences(of: "line", with: "LINE"))
    assertFirstFullyVisible(41)
  }

  func testScrollingFurtherAfterTypingKeepsTracking() {
    scroll(toLine: 11)
    harness.type("Z", atStartOfLine: 13)
    scroll(toLine: 51, past: 7)
    assertFirstFullyVisible(52)
    scroll(toLine: 3)
    assertFirstFullyVisible(3)
  }

  /// Edits land above the viewport without moving it when the caret is elsewhere — an agent's
  /// change, a reload, a replace-all — so these go straight to the text storage.
  private func replaceLines(_ lines: Range<Int>, with text: String) {
    let string = harness.textView.string
    let start = GoToLine.offset(forLine: lines.lowerBound, in: string)
    let end = GoToLine.offset(forLine: lines.upperBound, in: string)
    harness.textView.textStorage?.replaceCharacters(
      in: NSRange(location: start, length: end - start), with: text)
    harness.settle()
  }

  func testAddingAndRemovingLinesAboveTheViewportRenumbersTheVisibleLines() {
    scroll(toLine: 101)
    replaceLines(5..<5, with: "new\n")
    // The view stays put, so the row at the top now holds the old line 100, renumbered 101.
    assertFirstFullyVisible(101)
    let top = GoToLine.offset(forLine: 101, in: harness.textView.string)
    XCTAssertTrue((harness.textView.string as NSString).substring(from: top).hasPrefix("line 100\n"))

    replaceLines(5..<8, with: "")
    assertFirstFullyVisible(101)
    let newTop = GoToLine.offset(forLine: 101, in: harness.textView.string)
    XCTAssertTrue(
      (harness.textView.string as NSString).substring(from: newTop).hasPrefix("line 103\n"))
  }

  /// AppKit may scroll the gutter by moving its existing pixels and repainting only the newly
  /// exposed strip. Overlapping numbers appear when that strip is painted for a different scroll
  /// position than the moved pixels. A strip redraw must paint exactly what a full redraw would.
  func testAnExposedStripRepaintsTheSameLabelsAsAFullRedraw() {
    scroll(toLine: 11)
    let before = harness.visibleLabels()
    let delta = 6 * harness.lineHeight
    scroll(toLine: 17)
    let full = harness.visibleLabels()

    let moved = before.map {
      LineNumberLabel(
        number: $0.number, lineTop: $0.lineTop - delta, lineHeight: $0.lineHeight,
        baseline: $0.baseline - delta)
    }
    for label in moved where label.lineTop >= 0 {
      XCTAssertTrue(
        full.contains(label), "pixels moved by the scroll must match a fresh draw: \(label)")
    }

    let bounds = harness.ruler.bounds
    let strip = NSRect(x: 0, y: bounds.maxY - delta, width: bounds.width, height: delta)
    let stripLabels = harness.ruler.labelPlacements(in: strip)
    XCTAssertFalse(stripLabels.isEmpty)
    for label in stripLabels {
      XCTAssertTrue(full.contains(label), "the exposed strip must agree with a full draw: \(label)")
    }
  }
}
