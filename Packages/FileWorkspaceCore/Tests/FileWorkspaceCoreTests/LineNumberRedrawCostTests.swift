import AppKit
import XCTest

@testable import FileWorkspaceCore

/// How much work one gutter redraw does, counted rather than timed. Review 2026-09-29: a strip that
/// covered only the empty final line, or the inset below the text, found no glyphs in the rect, so
/// the walk restarted at line 1 and queried layout for every line in the file — 27.7 ms per
/// bottom-strip repaint on a 100k-line file.
@MainActor
final class LineNumberRedrawCostTests: XCTestCase {
  private let lineCount = 3_000
  private var harness: GutterHarness!

  override func setUp() async throws {
    harness = GutterHarness(text: GutterHarness.numberedLines(lineCount))
    harness.scroll(toY: harness.textView.frame.height - harness.scrollView.contentSize.height)
  }

  override func tearDown() async throws {
    harness = nil
  }

  /// The labels a redraw of `strip` paints, and how many line fragments it looked up to find them.
  private func redraw(_ strip: NSRect) -> (numbers: [Int], queries: Int) {
    let before = harness.layoutManager.lineFragmentQueries
    let numbers = harness.ruler.labelPlacements(in: strip).map(\.number)
    return (numbers, harness.layoutManager.lineFragmentQueries - before)
  }

  func testAStripOverOnlyTheEmptyFinalLineLooksUpAHandfulOfLines() {
    let finalLineTop = harness.expectedTop(ofLine: lineCount + 1)
    let bounds = harness.ruler.bounds
    XCTAssertLessThan(finalLineTop, bounds.maxY, "precondition: scrolled to the end of the file")
    let strip = NSRect(
      x: 0, y: finalLineTop + 1, width: bounds.width, height: bounds.maxY - finalLineTop - 1)

    let result = redraw(strip)
    XCTAssertEqual(result.numbers, [lineCount + 1])
    XCTAssertLessThanOrEqual(result.queries, 5, "a bottom strip must not walk the whole file")
  }

  func testAStripInTheInsetBelowTheTextLooksUpAHandfulOfLines() {
    let bounds = harness.ruler.bounds
    let strip = NSRect(x: 0, y: bounds.maxY - 3, width: bounds.width, height: 3)

    let result = redraw(strip)
    XCTAssertEqual(result.numbers, [])
    XCTAssertLessThanOrEqual(result.queries, 5, "a bottom strip must not walk the whole file")
  }

  func testAStripInTheMiddleStillFindsItsLinesCheaply() {
    harness.scroll(toY: harness.containerTop + 1_499 * harness.lineHeight)
    let bounds = harness.ruler.bounds
    let strip = NSRect(x: 0, y: 0, width: bounds.width, height: 3 * harness.lineHeight - 1)

    let result = redraw(strip)
    XCTAssertEqual(result.numbers, [1_500, 1_501, 1_502])
    XCTAssertLessThanOrEqual(result.queries, 10)
  }
}
