import XCTest
@testable import AgentSignalsCore

/// S1 #6 — `TerminalModeTracker`: bracketed paste on/off across split reads; visible output and the
/// paste echo since a mark (§3.4 rule 4, A3).
final class TerminalModeTrackerTests: XCTestCase {
  private func feed(_ tracker: TerminalModeTracker, _ text: String, at seconds: TimeInterval = 1) -> TerminalModeTracker {
    tracker.feeding(Data(text.utf8), at: Clock.at(seconds))
  }

  func testPasteModeStartsOff() {
    XCTAssertFalse(TerminalModeTracker().isBracketedPasteOn)
  }

  /// ⟲ `ESC[?2004h` turns paste mode on; `ESC[?2004l` turns it off.
  func testPasteModeFollowsSetAndReset() {
    let on = feed(TerminalModeTracker(), "\u{1B}[?2004h")
    XCTAssertTrue(on.isBracketedPasteOn)
    XCTAssertFalse(feed(on, "\u{1B}[?2004l").isBracketedPasteOn)
  }

  /// ⟲ The sequence split across reads (inside the parameter, and right after ESC) still counts.
  func testPasteModeAcrossSplitReads() {
    let splitInParameters = feed(feed(TerminalModeTracker(), "abc\u{1B}[?20"), "04h")
    XCTAssertTrue(splitInParameters.isBracketedPasteOn)
    let splitAfterEscape = feed(feed(feed(TerminalModeTracker(), "\u{1B}"), "[?2004"), "h")
    XCTAssertTrue(splitAfterEscape.isBracketedPasteOn)
  }

  /// ⟲ Several modes in one sequence; another private mode alone does not touch paste mode.
  func testCombinedAndUnrelatedModes() {
    let combined = feed(TerminalModeTracker(), "\u{1B}[?1004;2004h")
    XCTAssertTrue(combined.isBracketedPasteOn)
    XCTAssertTrue(feed(combined, "\u{1B}[?1003l\u{1B}[?25l").isBracketedPasteOn)
  }

  /// ⟲ Review #7: a second ESC starts the sequence over instead of being lost.
  func testADoubledEscapeStillSetsPasteMode() {
    XCTAssertTrue(feed(TerminalModeTracker(), "\u{1B}\u{1B}[?2004h").isBracketedPasteOn)
  }

  /// ⟲ Review #7: an ESC inside an unterminated OSC ends it, so the next real sequence counts.
  func testAnUnterminatedOSCCannotSwallowTheNextSequence() {
    XCTAssertTrue(feed(TerminalModeTracker(), "\u{1B}]0;title\u{1B}[?2004h").isBracketedPasteOn)
    XCTAssertTrue(feed(TerminalModeTracker(), "\u{1B}[?20\u{1B}[?2004h").isBracketedPasteOn, "an ESC inside a CSI starts a new one")
  }

  /// ⟲ Review #7: CAN and SUB abort a sequence; what follows is plain text.
  func testCancelAndSubstituteAbortASequence() {
    let cancelled = feed(TerminalModeTracker(), "\u{1B}[?20\u{18}04h")
    XCTAssertFalse(cancelled.isBracketedPasteOn)
    XCTAssertEqual(cancelled.visibleText(since: TerminalModeTracker().mark), "04h")
    XCTAssertFalse(feed(TerminalModeTracker(), "\u{1B}]0;x\u{1A}\u{1B}[?2004l").isBracketedPasteOn)
    XCTAssertTrue(feed(TerminalModeTracker(), "\u{1B}]0;x\u{1A}\u{1B}[?2004h").isBracketedPasteOn)
  }

  func testFullResetTurnsPasteModeOff() {
    XCTAssertFalse(feed(feed(TerminalModeTracker(), "\u{1B}[?2004h"), "\u{1B}c").isBracketedPasteOn)
  }

  /// ⟲ Text is visible output; mode switches, cursor moves, colors, queries and OSC titles are not.
  func testOnlyVisibleOutputMovesTheClock() {
    let quietBytes = "\u{1B}[?2004h\u{1B}[3;4H\u{1B}[0m\u{1B}[c\u{1B}[6n\u{1B}]0;title\u{7}\u{1B}]11;?\u{1B}\\\r\n"
    let quiet = feed(TerminalModeTracker(), quietBytes, at: 3)
    XCTAssertNil(quiet.lastVisibleOutputAt)
    XCTAssertEqual(feed(quiet, "❯ ", at: 4).lastVisibleOutputAt, Clock.at(4))
    XCTAssertEqual(feed(quiet, "\u{1B}[2K", at: 5).lastVisibleOutputAt, Clock.at(5))
  }

  /// ⟲ An OSC string split across reads hides its text; the text after it is visible.
  func testOSCStringAcrossReadsIsNotVisible() {
    let inside = feed(TerminalModeTracker(), "\u{1B}]0;long ti", at: 1)
    let closed = feed(inside, "tle\u{7}", at: 2)
    XCTAssertNil(closed.lastVisibleOutputAt)
    XCTAssertEqual(feed(closed, "x", at: 3).lastVisibleOutputAt, Clock.at(3))
  }

  /// ⟲ The paste echo: visible output since a mark.
  func testEchoSinceAMark() {
    let ready = TerminalModeTracker.readyForPaste()
    let mark = ready.mark
    XCTAssertFalse(ready.hasVisibleOutput(since: mark))
    XCTAssertFalse(feed(ready, "\u{1B}[?25h", at: 10.1).hasVisibleOutput(since: mark))
    XCTAssertTrue(feed(ready, "[Pasted text #1 +3 lines]", at: 10.1).hasVisibleOutput(since: mark))
  }

  /// ⟲ The visible text since a mark, without escape sequences, for the paste-echo check; nil once
  /// more than the kept amount came since.
  func testVisibleTextSinceAMark() {
    let ready = TerminalModeTracker.readyForPaste()
    let mark = ready.mark
    let echoed = feed(ready, "\u{1B}[2K\u{1B}[1mCommand\u{1B}[0mOS 1a2b\r\n3c4d", at: 10.1)
    XCTAssertEqual(echoed.visibleText(since: mark), "CommandOS 1a2b3c4d")
    XCTAssertEqual(echoed.visibleText(since: echoed.mark), "")
    let flooded = feed(echoed, String(repeating: "x", count: TerminalModeTracker.maxRecentTextBytes + 1), at: 10.2)
    XCTAssertNil(flooded.visibleText(since: mark))
  }

  func testQuietForAGivenTime() {
    let ready = TerminalModeTracker.readyForPaste(lastOutput: 4)
    XCTAssertFalse(ready.isQuiet(for: 1.0, now: Clock.at(4.5)))
    XCTAssertTrue(ready.isQuiet(for: 1.0, now: Clock.at(5)))
  }
}
