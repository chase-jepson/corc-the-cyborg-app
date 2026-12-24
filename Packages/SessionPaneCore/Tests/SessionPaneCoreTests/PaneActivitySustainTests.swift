import Foundation
import XCTest

@testable import SessionPaneCore

/// A Waiting pane turns Working only on SUSTAINED visible output, never on one redraw (Chase decision
/// 2026-09-29). The bug: clicking a waiting Claude pane made Claude draw, then erase, its "Image in
/// clipboard" hint — two one-off redraws — and each flipped the pane green for ~5 s.
final class PaneActivitySustainTests: XCTestCase {
  private let second: UInt64 = 1_000_000_000
  private let millisecond: UInt64 = 1_000_000
  private let focusIn = Data("\u{1B}[I".utf8)
  private let focusOut = Data("\u{1B}[O".utf8)

  /// Printed at 1 s, then quiet: Waiting since 1 s from 6 s on.
  private func waitingPane() -> PaneActivity {
    let activity = PaneActivity(launchedAtNanos: 0)
    activity.recordOutput(Data(CapturedFrames.codexComposer.utf8), atNanos: 1 * second)
    return activity
  }

  private func status(_ activity: PaneActivity, at nanos: UInt64) -> PaneStatus {
    PaneStatusClassifier.classify(activity.snapshot(), kind: .agent, nowNanos: nanos)
  }

  private func record(_ activity: PaneActivity, _ frame: String, at nanos: UInt64) {
    activity.recordOutput(Data(frame.utf8), atNanos: nanos)
  }

  /// Feeds `frame` every `interval` from `start`, at most `count` times; returns when the pane first
  /// reads Working, or nil.
  private func firstWorking(
    _ activity: PaneActivity, frame: String, from start: UInt64, every interval: UInt64, count: Int
  ) -> UInt64? {
    for index in 0..<UInt64(count) {
      let at = start + index * interval
      record(activity, frame, at: at)
      if status(activity, at: at) == .working { return at }
    }
    return nil
  }

  func testTheClipboardHintAppearingAndClearingLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    record(activity, CapturedFrames.claudeClipboardHint, at: 20 * second)
    XCTAssertEqual(status(activity, at: 20 * second + 1), .waiting(sinceNanos: 1 * second))
    record(activity, CapturedFrames.claudeClipboardHintClear, at: 28 * second)
    XCTAssertEqual(status(activity, at: 28 * second + 1), .waiting(sinceNanos: 1 * second))
  }

  func testAOneOffBurstOfRedrawsLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    // One burst under a quarter second, straddling a bucket boundary (20.25 s).
    for offset: UInt64 in [200, 210, 260, 320, 400, 440] {
      record(activity, CapturedFrames.claudeSpinner, at: 20 * second + offset * millisecond)
    }
    XCTAssertEqual(status(activity, at: 20 * second + 441 * millisecond), .waiting(sinceNanos: 1 * second))
  }

  func testAFocusInThenARedrawLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    let focusAt = 20 * second
    activity.recordInput(focusIn, atNanos: focusAt)
    // Four separate redraws after the focus report — sustained enough to count, were it not for the
    // focus — ending with the hint where the live capture drew it (+1.018 s).
    for offset: UInt64 in [100, 400, 700] {
      record(activity, CapturedFrames.claudeSpinner, at: focusAt + offset * millisecond)
    }
    record(activity, CapturedFrames.claudeClipboardHint, at: focusAt + 1_018 * millisecond)
    XCTAssertEqual(status(activity, at: focusAt + 1_019 * millisecond), .waiting(sinceNanos: 1 * second))
  }

  func testAFocusOutThenARedrawLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    let focusAt = 20 * second
    activity.recordInput(focusOut, atNanos: focusAt)
    for offset: UInt64 in [100, 400, 700, 1_000] {
      record(activity, CapturedFrames.claudeSpinner, at: focusAt + offset * millisecond)
    }
    XCTAssertEqual(status(activity, at: focusAt + 1_001 * millisecond), .waiting(sinceNanos: 1 * second))
  }

  func testAFocusReportOnlyHidesOutputForItsWindow() {
    let activity = waitingPane()
    activity.recordInput(focusIn, atNanos: 20 * second)
    let start = 20 * second + PaneActivity.focusRedrawWindowNanos + 1
    let working = firstWorking(activity, frame: CapturedFrames.claudeSpinner, from: start, every: 100 * millisecond, count: 20)
    XCTAssertNotNil(working)
  }

  /// Review 2026-09-29: the focus window once hid ALL output, so focus toggled every 1.0–1.4 s chained
  /// the windows and a busy pane read Waiting.
  func testRapidFocusTogglesKeepAWorkingPaneWorking() {
    let activity = PaneActivity(launchedAtNanos: 0)
    var nextFocusAt = 1 * second
    var isFocusIn = true
    for tick: UInt64 in 0..<200 {
      let at = tick * 100 * millisecond
      if at >= nextFocusAt {
        activity.recordInput(isFocusIn ? focusIn : focusOut, atNanos: at)
        isFocusIn.toggle()
        nextFocusAt += (tick % 2 == 0 ? 1_000 : 1_400) * millisecond
      }
      record(activity, CapturedFrames.claudeSpinner, at: at + millisecond)
    }
    XCTAssertEqual(status(activity, at: 20 * second), .working)
  }

  /// Review 2026-09-29: click a waiting pane, answer "1" at +0.3 s — it read Working only at +2.0 s.
  func testTypingAReplyEndsTheFocusWindow() throws {
    let activity = waitingPane()
    activity.recordInput(focusIn, atNanos: 20 * second)
    let typedAt = 20 * second + 300 * millisecond
    activity.recordInput(Data("1".utf8), atNanos: typedAt)
    let working = try XCTUnwrap(
      firstWorking(
        activity, frame: CapturedFrames.claudeSpinner, from: typedAt + 50 * millisecond, every: 100 * millisecond,
        count: 30))
    XCTAssertLessThanOrEqual(working - typedAt, 1 * second)
  }

  /// Claude tracks every mouse move (DECSET 1003): the click that focuses a pane sends mouse reports
  /// right after the focus-in. They are the terminal's, not typing, and keep the window open.
  func testTheFocusingClicksMouseReportsKeepTheFocusWindow() {
    let activity = waitingPane()
    let focusAt = 20 * second
    activity.recordInput(focusIn, atNanos: focusAt)
    for report in ["\u{1B}[<0;10;5M", "\u{1B}[<0;10;5m", "\u{1B}[<35;11;5M"] {
      activity.recordInput(Data(report.utf8), atNanos: focusAt + 10 * millisecond)
    }
    for offset: UInt64 in [100, 400, 700, 1_000] {
      record(activity, CapturedFrames.claudeSpinner, at: focusAt + offset * millisecond)
    }
    XCTAssertEqual(status(activity, at: focusAt + 1_001 * millisecond), .waiting(sinceNanos: 1 * second))
  }

  func testTypingIsNotAFocusReport() {
    let activity = waitingPane()
    activity.recordInput(Data("hi\r".utf8), atNanos: 20 * second)
    let working = firstWorking(
      activity, frame: CapturedFrames.claudeSpinner, from: 20 * second + millisecond, every: 100 * millisecond, count: 20)
    XCTAssertNotNil(working)
  }

  func testASustainedSpinnerWakesAWaitingPaneWithinASecond() throws {
    let activity = waitingPane()
    let start = 20 * second
    let working = try XCTUnwrap(
      firstWorking(activity, frame: CapturedFrames.claudeSpinner, from: start, every: 100 * millisecond, count: 30))
    XCTAssertGreaterThan(working, start, "one frame alone must not wake the pane")
    XCTAssertLessThanOrEqual(working - start, 1 * second)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, working)
  }

  /// The longest gap seen in a busy Claude's spinner (live, 2026-09-29) was 0.46 s.
  func testTheSlowestSpinnerSeenStillWakesAWaitingPaneWithinASecond() throws {
    let activity = waitingPane()
    let start = 20 * second
    let working = try XCTUnwrap(
      firstWorking(activity, frame: CapturedFrames.claudeSpinner, from: start, every: 460 * millisecond, count: 10))
    XCTAssertLessThanOrEqual(working - start, 1 * second)
  }

  func testTheCodexFocusPayloadNeverWakesAWaitingPane() {
    let activity = waitingPane()
    let working = firstWorking(
      activity, frame: CapturedFrames.codexFocusRedraw, from: 20 * second, every: 100 * millisecond, count: 30)
    XCTAssertNil(working)
    XCTAssertEqual(status(activity, at: 23 * second), .waiting(sinceNanos: 1 * second))
  }

  /// Working → Waiting is unchanged: while Working, any one frame still counts, and the pane reads
  /// Waiting exactly the idle threshold after its last output.
  func testOneFrameStillKeepsAWorkingPaneWorking() {
    let activity = waitingPane()
    record(activity, CapturedFrames.claudeSpinner, at: 5_900 * millisecond)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 5_900 * millisecond)
    XCTAssertEqual(status(activity, at: 10_899 * millisecond), .working)
    XCTAssertEqual(status(activity, at: 10_900 * millisecond), .waiting(sinceNanos: 5_900 * millisecond))
  }

  func testTheFocusWindowIsLongerThanTheHintDelay() {
    // Live: the hint came 1.018 s after the focus-in.
    XCTAssertGreaterThan(PaneActivity.focusRedrawWindowNanos, 1_018 * millisecond)
  }
}
