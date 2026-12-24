import XCTest

@testable import FileWorkspaceCore

/// The pure half of go-to-line (⌘L): given a buffer's text and a 1-based line number, compute the
/// UTF-16 character offset (the unit `NSRange`/`NSTextView` selection uses) of that line's start, so
/// the editor can select and scroll to it. Line boundaries follow `NSString`'s notion of a line (LF,
/// CRLF, CR), matching what `NSTextView` itself will scroll to. Out-of-range line numbers clamp to the
/// nearest valid line rather than crashing or landing nowhere.
final class GoToLineTests: XCTestCase {
  func testLineOneStartsAtOffsetZero() {
    let text = "alpha\nbeta\ngamma"
    XCTAssertEqual(GoToLine.offset(forLine: 1, in: text), 0)
  }

  func testAMiddleLineStartsAfterThePriorLineTerminators() {
    let text = "alpha\nbeta\ngamma"
    // "alpha\n" is 6 UTF-16 units, so "beta" starts at offset 6.
    XCTAssertEqual(GoToLine.offset(forLine: 2, in: text), 6)
  }

  func testTheLastLineIsReachable() {
    let text = "alpha\nbeta\ngamma"
    // "alpha\n" (6) + "beta\n" (5) = 11.
    XCTAssertEqual(GoToLine.offset(forLine: 3, in: text), 11)
  }

  func testALinePastTheEndClampsToTheStartOfTheLastLine() {
    let text = "alpha\nbeta\ngamma"
    XCTAssertEqual(GoToLine.offset(forLine: 3, in: text), GoToLine.offset(forLine: 999, in: text))
  }

  func testLineZeroOrNegativeClampsToLineOne() {
    let text = "alpha\nbeta\ngamma"
    XCTAssertEqual(GoToLine.offset(forLine: 0, in: text), 0)
    XCTAssertEqual(GoToLine.offset(forLine: -5, in: text), 0)
  }

  func testAnEmptyFileAlwaysReturnsOffsetZero() {
    XCTAssertEqual(GoToLine.offset(forLine: 1, in: ""), 0)
    XCTAssertEqual(GoToLine.offset(forLine: 50, in: ""), 0)
  }

  func testATrailingNewlineExposesAReachableEmptyFinalLine() {
    let text = "a\nb\n"
    // "a\n" (2) + "b\n" (2) = 4 — the empty line after the final newline.
    XCTAssertEqual(GoToLine.offset(forLine: 3, in: text), 4)
    // Requesting past it clamps to that same empty final line, not off the end.
    XCTAssertEqual(GoToLine.offset(forLine: 4, in: text), 4)
  }

  func testCRLFLineEndingsAreHandledAsSingleTerminators() {
    let text = "alpha\r\nbeta\r\ngamma"
    // "alpha\r\n" is 7 UTF-16 units, so "beta" starts at offset 7, not 8.
    XCTAssertEqual(GoToLine.offset(forLine: 2, in: text), 7)
    // "beta\r\n" is 6 more units: 7 + 6 = 13.
    XCTAssertEqual(GoToLine.offset(forLine: 3, in: text), 13)
  }

  func testOffsetNeverExceedsTheTextLength() {
    let text = "short"
    let offset = GoToLine.offset(forLine: 999, in: text)
    XCTAssertLessThanOrEqual(offset, (text as NSString).length)
  }
}
