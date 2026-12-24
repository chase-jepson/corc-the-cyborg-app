import AppKit
import XCTest

@testable import FileWorkspaceCore

/// The gutter's numbering unit: given a text view's live layout and a rect in the text view's own
/// coordinates, which line numbers go at which y. Line boundaries match `GoToLine`.
@MainActor
final class LineNumberLayoutTests: XCTestCase {
  private func labels(_ harness: GutterHarness, in rect: NSRect? = nil) -> [LineNumberLabel] {
    LineNumberLayout.labels(
      of: harness.textView, in: rect ?? harness.textView.bounds,
      lines: LineStartIndex(harness.textView.string as NSString), emptyLineHeight: 14)
  }

  private func numbers(_ text: String) -> [Int] {
    labels(GutterHarness(text: text)).map(\.number)
  }

  func testEachLineGetsItsNumberAtItsOwnTop() {
    let harness = GutterHarness(text: "a\nb\nc")
    let result = labels(harness)
    XCTAssertEqual(result.map(\.number), [1, 2, 3])
    for label in result {
      XCTAssertEqual(
        label.lineTop,
        harness.containerTop + CGFloat(label.number - 1) * harness.lineHeight, accuracy: 0.5)
    }
  }

  func testATrailingNewlineLabelsTheEmptyFinalLine() {
    XCTAssertEqual(numbers("a\nb\n"), [1, 2, 3])
  }

  func testNoTrailingNewlineStopsAtTheLastLine() {
    XCTAssertEqual(numbers("a\nb"), [1, 2])
  }

  func testAnEmptyFileShowsLineOne() {
    XCTAssertEqual(numbers(""), [1])
  }

  func testCRLFAndCRAreEachOneTerminator() {
    XCTAssertEqual(numbers("a\r\nb\rc"), [1, 2, 3])
  }

  func testEveryTerminatorKindStartsANewNumberedLine() {
    let harness = GutterHarness(text: "a\nb\r\nc\rd\u{85}e\u{2028}f\u{2029}g")
    let result = labels(harness)
    XCTAssertEqual(result.map(\.number), Array(1...7))
    for (upper, lower) in zip(result, result.dropFirst()) {
      XCTAssertEqual(lower.lineTop, upper.lineTop + upper.lineHeight, accuracy: 0.5)
    }
  }

  func testAWrappedLineGetsOneLabelOnItsFirstFragment() {
    let long = String(repeating: "word ", count: 60)
    let harness = GutterHarness(text: "a\n\(long)\nc", width: 200)
    let result = labels(harness)
    XCTAssertEqual(result.map(\.number), [1, 2, 3])
    guard result.count == 3 else { return }
    XCTAssertGreaterThan(
      result[2].lineTop - result[1].lineTop, 2 * harness.lineHeight,
      "precondition: line 2 wraps onto several fragments, and line 3 starts below them all")
  }

  func testOnlyLinesInsideTheRectAreLabeled() {
    let harness = GutterHarness(text: GutterHarness.numberedLines(200))
    let top = harness.containerTop + 49 * harness.lineHeight
    let rect = NSRect(x: 0, y: top, width: 100, height: 10 * harness.lineHeight - 1)
    XCTAssertEqual(labels(harness, in: rect).map(\.number), Array(50...59))
  }

  func testTheEmptyFinalLineIsLabeledWhenItIsTheOnlyLineInTheRect() {
    let harness = GutterHarness(text: GutterHarness.numberedLines(200))
    let top = harness.containerTop + 200 * harness.lineHeight
    let rect = NSRect(x: 0, y: top + 1, width: 100, height: harness.lineHeight - 2)
    XCTAssertEqual(labels(harness, in: rect).map(\.number), [201])
  }

  func testLineNumberContainingCountsTerminatorsBeforeTheLocation() {
    let lines = LineStartIndex("a\nbb\r\ncc" as NSString)
    XCTAssertEqual(lines.lineNumber(containing: 0), 1)
    XCTAssertEqual(lines.lineNumber(containing: 2), 2)
    XCTAssertEqual(lines.lineNumber(containing: 6), 3)
    XCTAssertEqual(lines.lineNumber(containing: 8), 3)
  }
}
