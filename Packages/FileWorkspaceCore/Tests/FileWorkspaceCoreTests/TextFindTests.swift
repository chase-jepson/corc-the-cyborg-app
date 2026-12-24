import XCTest

@testable import FileWorkspaceCore

/// Find-in-file matching. Match offsets are UTF-16 code-unit ranges — the unit `NSTextView`/`NSRange`
/// selection uses — so the view can select a match directly without re-deriving offsets. Case-
/// insensitive by default; next/prev wrap around.
final class TextFindTests: XCTestCase {
  func testFindsAllNonOverlappingMatches() {
    let state = FindState.find("lo", in: "hello world lo")
    XCTAssertEqual(state.matches, [3..<5, 12..<14])
    XCTAssertEqual(state.current, 0)
    XCTAssertEqual(state.currentRange, 3..<5)
  }

  func testIsCaseInsensitiveByDefault() {
    let state = FindState.find("hello", in: "Hello hello HELLO")
    XCTAssertEqual(state.matches.count, 3)
  }

  func testCaseSensitiveMatchingIsExact() {
    let state = FindState.find("Hello", in: "Hello hello HELLO", caseSensitive: true)
    XCTAssertEqual(state.matches, [0..<5])
  }

  func testAnEmptyQueryFindsNothing() {
    let state = FindState.find("", in: "some text")
    XCTAssertTrue(state.matches.isEmpty)
    XCTAssertNil(state.current)
    XCTAssertNil(state.currentRange)
  }

  func testAQueryWithNoMatchesHasNoCurrent() {
    let state = FindState.find("zzz", in: "some text")
    XCTAssertTrue(state.matches.isEmpty)
    XCTAssertNil(state.current)
  }

  func testMatchOffsetsAreUTF16CodeUnitsNotCharacters() {
    // "a😀b": 'a'=unit 0, '😀' is a surrogate PAIR spanning units 1..3, 'b'=unit 3. A Character-based
    // offset would report 'b' at 2 and mis-select in NSTextView.
    let state = FindState.find("b", in: "a😀b")
    XCTAssertEqual(state.matches, [3..<4])
  }

  func testNextWrapsForwardThroughMatches() {
    var state = FindState.find("a", in: "a a a")  // 3 matches at 0,2,4
    XCTAssertEqual(state.current, 0)
    state = state.movingToNext()
    XCTAssertEqual(state.current, 1)
    state = state.movingToNext()
    XCTAssertEqual(state.current, 2)
    state = state.movingToNext()
    XCTAssertEqual(state.current, 0, "next wraps from the last match to the first")
  }

  func testPreviousWrapsBackwardThroughMatches() {
    var state = FindState.find("a", in: "a a a")
    XCTAssertEqual(state.current, 0)
    state = state.movingToPrevious()
    XCTAssertEqual(state.current, 2, "previous wraps from the first match to the last")
    state = state.movingToPrevious()
    XCTAssertEqual(state.current, 1)
  }

  func testNextOnAnEmptyResultStaysEmpty() {
    let state = FindState.find("zzz", in: "text").movingToNext()
    XCTAssertNil(state.current)
  }

  // MARK: - Review L4: a search the user did not start keeps the caret

  /// "lo" in "hello world lo lo": matches at 3, 12 and 15.
  private let text = "hello world lo lo"

  func testASearchKeepingTheCaretChoosesNoMatch() {
    let state = FindState.find("lo", in: text, keepingCaret: 7..<7)

    XCTAssertEqual(state.matches, [3..<5, 12..<14, 15..<17])
    XCTAssertNil(state.current, "the caret moved onto a match")
    XCTAssertNil(state.currentRange)
  }

  func testNextGoesOnFromTheKeptCaret() {
    XCTAssertEqual(FindState.find("lo", in: text, keepingCaret: 7..<7).movingToNext().currentRange, 12..<14)
    XCTAssertEqual(FindState.find("lo", in: text, keepingCaret: 12..<12).movingToNext().currentRange, 12..<14, "a match at the caret")
    XCTAssertEqual(FindState.find("lo", in: text, keepingCaret: 16..<16).movingToNext().currentRange, 3..<5, "wraps")
  }

  func testPreviousGoesBackFromTheKeptCaret() {
    XCTAssertEqual(FindState.find("lo", in: text, keepingCaret: 7..<7).movingToPrevious().currentRange, 3..<5)
    XCTAssertEqual(FindState.find("lo", in: text, keepingCaret: 2..<2).movingToPrevious().currentRange, 15..<17, "wraps")
  }

  /// The caret selects a match exactly (it was the current one when the tab was left): it stays current.
  func testACaretOnAMatchKeepsItCurrent() {
    let state = FindState.find("lo", in: text, keepingCaret: 12..<14)

    XCTAssertEqual(state.current, 1)
    XCTAssertEqual(state.movingToNext().currentRange, 15..<17)
  }

  /// The user clicked away from the current match: Next goes on from where they clicked.
  func testAnchoringAtTheCaretMovesNextFromIt() {
    let state = FindState.find("lo", in: text).anchored(at: 13..<13)

    XCTAssertNil(state.current)
    XCTAssertEqual(state.movingToNext().currentRange, 15..<17)
    XCTAssertEqual(FindState.find("lo", in: text).anchored(at: 3..<5).current, 0)
  }

  func testWithNoMatchesKeepingTheCaretFindsNothing() {
    let state = FindState.find("zz", in: text, keepingCaret: 4..<4)

    XCTAssertNil(state.current)
    XCTAssertNil(state.movingToNext().currentRange)
  }
}
