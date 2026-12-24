import Foundation
import XCTest
@testable import AgentSignalsCore

/// CT-122: whether the CLI shows its cursor, from its output (`ESC[?25h` / `ESC[?25l`). Codex hides it
/// while the `/subagents` picker covers its input box, so a hidden cursor makes the screen check fail
/// closed. The live Codex bytes run through it in SwiftTermContract's `CodexSubAgentScreenTests`.
final class CursorVisibilityTrackerTests: XCTestCase {
  private func feeding(_ chunks: String...) -> CursorVisibilityTracker {
    chunks.reduce(CursorVisibilityTracker()) { $0.feeding(Array($1.utf8)) }
  }

  /// ⟲ Shown at start; the last `?25l` or `?25h` wins, alone or among other modes.
  func testTheLastCursorModeWins() {
    XCTAssertTrue(CursorVisibilityTracker().isCursorVisible)
    XCTAssertFalse(feeding("\u{1B}[?25l").isCursorVisible)
    XCTAssertTrue(feeding("\u{1B}[?25l", "x\u{1B}[?25h").isCursorVisible)
    XCTAssertFalse(feeding("\u{1B}[?1049;25l").isCursorVisible)
    XCTAssertTrue(feeding("\u{1B}[?25l\u{1B}[?2004;25h").isCursorVisible)
  }

  /// ⟲ A sequence split across reads still counts.
  func testASplitSequenceCounts() {
    XCTAssertFalse(feeding("\u{1B}", "[?2", "5l").isCursorVisible)
    XCTAssertTrue(feeding("\u{1B}[?25l", "\u{1B}[", "?25", "h").isCursorVisible)
  }

  /// ⟲ Other modes, a non-private `25`, `?125`, text and a cancelled sequence change nothing; a full
  /// reset shows the cursor.
  func testOnlyTheCursorModeAndAResetCount() {
    XCTAssertTrue(feeding("\u{1B}[?2004l\u{1B}[?1049h\u{1B}[25l\u{1B}[?125l[?25l").isCursorVisible)
    XCTAssertTrue(feeding("\u{1B}[?25\u{18}l").isCursorVisible)
    XCTAssertTrue(feeding("\u{1B}[?25l", "\u{1B}c").isCursorVisible)
  }

  /// ⟲ lane-prec review SHOULD-3: focus reports (DECSET 1004) are off at start; the last `?1004h` or
  /// `?1004l` wins, alone, among other modes or split; `?10041` is not it; a full reset turns them off. The
  /// cursor mode is not touched.
  func testTheFocusReportModeIsTracked() {
    XCTAssertFalse(CursorVisibilityTracker().isFocusReporting)
    XCTAssertTrue(feeding("\u{1B}[?1004h").isFocusReporting)
    XCTAssertTrue(feeding("\u{1B}[?2004;1004h").isFocusReporting)
    XCTAssertTrue(feeding("\u{1B}[?10", "04h").isFocusReporting)
    XCTAssertFalse(feeding("\u{1B}[?1004h", "\u{1B}[?1004l").isFocusReporting)
    XCTAssertFalse(feeding("\u{1B}[?10041h\u{1B}[1004h").isFocusReporting)
    XCTAssertFalse(feeding("\u{1B}[?1004h", "\u{1B}c").isFocusReporting)
    XCTAssertTrue(feeding("\u{1B}[?1004h").isCursorVisible)
  }

  /// ⟲ A title or other string sequence can't hide the cursor; ESC ends an unterminated one, as in a
  /// terminal, so the next real sequence counts.
  func testAStringSequenceCannotHideTheCursor() {
    XCTAssertTrue(feeding("\u{1B}]0;[?25l title\u{07}").isCursorVisible)
    XCTAssertFalse(feeding("\u{1B}]0;title\u{1B}[?25l").isCursorVisible)
  }
}
