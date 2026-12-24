import Foundation
import XCTest

@testable import SessionPaneCore

/// A key Chase types is echoed by the agent; that echo is not the agent working (QA 2026-09-30). The
/// bug: typing a prompt into a Waiting agent without pressing Return made the echo read as Working, so
/// the pane went Waiting again 5 s later — and posted a "waiting on you" banner once Chase had switched
/// apps.
final class PaneActivityEchoTests: XCTestCase {
  private let second: UInt64 = 1_000_000_000
  private let millisecond: UInt64 = 1_000_000

  /// Printed at 1 s, then quiet: Waiting since 1 s from 6 s on.
  private func waitingPane() -> PaneActivity {
    let activity = PaneActivity(launchedAtNanos: 0)
    activity.recordOutput(Data(CapturedFrames.codexComposer.utf8), atNanos: 1 * second)
    return activity
  }

  private func status(_ activity: PaneActivity, at nanos: UInt64, kind: SessionPaneMetadata.Kind = .agent) -> PaneStatus {
    PaneStatusClassifier.classify(activity.snapshot(), kind: kind, nowNanos: nanos)
  }

  private func record(_ activity: PaneActivity, _ frame: String, at nanos: UInt64) {
    activity.recordOutput(Data(frame.utf8), atNanos: nanos)
  }

  /// Types `count` keys `every` apart from `start`, each echoed `echoDelay` later; returns when the
  /// last key was typed.
  @discardableResult
  private func type(
    _ activity: PaneActivity, key: String = "e", echo: String = CapturedFrames.claudeEcho, count: Int,
    from start: UInt64, every interval: UInt64, echoDelay: UInt64 = 2_000_000
  ) -> UInt64 {
    var last = start
    for index in 0..<UInt64(count) {
      last = start + index * interval
      activity.recordInput(Data(key.utf8), atNanos: last)
      record(activity, echo, at: last + echoDelay)
    }
    return last
  }

  func testTypingIntoAWaitingAgentWithoutReturnLeavesItWaiting() {
    let activity = waitingPane()
    var notWaiting: [UInt64] = []
    for index: UInt64 in 0..<40 {
      let keyAt = 20 * second + index * 150 * millisecond
      type(activity, count: 1, from: keyAt, every: 0)
      for at in [keyAt + 3 * millisecond, keyAt + 100 * millisecond] where status(activity, at: at) != .waiting(sinceNanos: 1 * second) {
        notWaiting.append(at)
      }
    }
    XCTAssertEqual(notWaiting.first, nil, "\(notWaiting.count) checks not Waiting")
    XCTAssertEqual(status(activity, at: 40 * second), .waiting(sinceNanos: 1 * second))
  }

  /// The reported bug, end to end: Chase types into a Waiting agent he can see, leaves the prompt
  /// unsent, and switches apps. No banner.
  func testTypingWithoutReturnThenSwitchingAppsNeverAlerts() {
    let activity = waitingPane()
    let pane = UUID()
    var policy = WaitingAlertPolicy()
    var alerts: [UUID] = []
    let lastKeyAt: UInt64 = 23 * second
    // A 50 ms tick: a key every 150 ms from 20 s to 23 s, a status poll every 250 ms; Chase switches
    // apps half a second after his last key.
    for tick: UInt64 in 380..<800 {
      let at = tick * 50 * millisecond
      if at >= 20 * second, at <= lastKeyAt, (at - 20 * second) % (150 * millisecond) == 0 {
        type(activity, count: 1, from: at, every: 0)
      }
      guard tick % 5 == 0 else { continue }
      let statuses = [pane: status(activity, at: at + 5 * millisecond)]
      let isFrontmost = at <= lastKeyAt + 500 * millisecond
      alerts += policy.update(statuses: statuses, appIsFrontmost: isFrontmost, nowNanos: at + 5 * millisecond).alerts
    }
    XCTAssertEqual(alerts, [])
  }

  /// Codex echoes a key ~22 ms later, a larger redraw as several reads.
  func testCodexsEchoLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    for index: UInt64 in 0..<30 {
      let at = 20 * second + index * 120 * millisecond
      activity.recordInput(Data("o".utf8), atNanos: at)
      record(activity, CapturedFrames.codexClear, at: at + 22 * millisecond)
      record(activity, CapturedFrames.codexEcho, at: at + 22 * millisecond + 300_000)
      record(activity, CapturedFrames.codexComposer, at: at + 23 * millisecond)
    }
    XCTAssertEqual(status(activity, at: 30 * second), .waiting(sinceNanos: 1 * second))
  }

  /// The agent finished at 10 s; Chase starts typing his reply before the pane reads Waiting. His echo
  /// must not hold the pane Working: it goes Waiting 5 s after the agent's own last output.
  func testTypingAfterTheAgentFinishesDoesNotKeepItWorking() {
    let activity = PaneActivity(launchedAtNanos: 0)
    for tick: UInt64 in 0...100 {
      record(activity, CapturedFrames.claudeSpinner, at: tick * 100 * millisecond)
    }
    type(activity, count: 60, from: 11 * second, every: 150 * millisecond)
    XCTAssertEqual(status(activity, at: 15 * second), .waiting(sinceNanos: 10 * second))
    XCTAssertEqual(status(activity, at: 21 * second), .waiting(sinceNanos: 10 * second))
  }

  /// Return sends the prompt: what follows is the agent working, and reads Working within a second.
  func testReturnAfterTypingStillReadsWorkingWithinASecond() throws {
    let activity = waitingPane()
    let last = type(activity, count: 10, from: 20 * second, every: 150 * millisecond)
    let returnAt = last + 150 * millisecond
    activity.recordInput(Data("\r".utf8), atNanos: returnAt)
    var working: UInt64?
    for index: UInt64 in 0..<30 {
      let at = returnAt + 5 * millisecond + index * 100 * millisecond
      record(activity, CapturedFrames.claudeSpinner, at: at)
      if status(activity, at: at) == .working {
        working = at
        break
      }
    }
    let workingAt = try XCTUnwrap(working)
    XCTAssertLessThanOrEqual(workingAt - returnAt, 1 * second)
  }

  /// Return is never echo: the agent's first output after it counts at once.
  func testTheOutputRightAfterReturnCounts() {
    let activity = PaneActivity(launchedAtNanos: 0)
    record(activity, CapturedFrames.claudeSpinner, at: 1 * second)
    activity.recordInput(Data("e".utf8), atNanos: 2 * second)
    activity.recordInput(Data("\r".utf8), atNanos: 2 * second + 10 * millisecond)
    record(activity, CapturedFrames.claudeSpinner, at: 2 * second + 15 * millisecond)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 2 * second + 15 * millisecond)
  }

  /// A pasted block with line breaks lands in the prompt; it is not sent, so its redraw is echo. Sent
  /// here as one write; SwiftTerm sends it as three (next test).
  func testAMultiLinePasteIsEchoedNotSent() {
    let activity = PaneActivity(launchedAtNanos: 0)
    record(activity, CapturedFrames.claudeSpinner, at: 1 * second)
    activity.recordInput(Data("\u{1B}[200~one\rtwo\u{1B}[201~".utf8), atNanos: 2 * second)
    record(activity, CapturedFrames.claudeEcho, at: 2 * second + 5 * millisecond)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 1 * second)
  }

  /// Review 2026-09-30: SwiftTerm 1.18.0 sends a paste as three writes — `ESC[200~`, the clipboard's
  /// text, `ESC[201~` (`MacTerminalView.insertText(_:replacementRange:isPaste:)`). The text write alone
  /// has line breaks, yet the paste is not sent: its redraw is echo, not the agent working.
  func testAMultiLinePasteAsSwiftTermSendsItIsEchoedNotSent() {
    for text in ["one\ntwo\n", "one\r\ntwo"] {
      let activity = PaneActivity(launchedAtNanos: 0)
      record(activity, CapturedFrames.claudeSpinner, at: 1 * second)
      for write in ["\u{1B}[200~", text, "\u{1B}[201~"] {
        activity.recordInput(Data(write.utf8), atNanos: 2 * second)
      }
      record(activity, CapturedFrames.claudeEcho, at: 2 * second + 5 * millisecond)
      XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 1 * second, "paste \(text.debugDescription)")
    }
  }

  /// Busy Claude redraws every ~110 ms. Chase typing a follow-up at 8 keys a second (fast) must not
  /// hide that: the pane stays Working the whole time.
  func testABusyAgentStaysWorkingWhileChaseTypes() {
    let activity = PaneActivity(launchedAtNanos: 0)
    var nextKeyAt = 2 * second
    var notWorking: [UInt64] = []
    for tick: UInt64 in 0..<182 {
      let at = tick * 110 * millisecond
      while nextKeyAt <= at, nextKeyAt < 18 * second {
        activity.recordInput(Data("e".utf8), atNanos: nextKeyAt)
        record(activity, CapturedFrames.claudeEcho, at: nextKeyAt + 2 * millisecond)
        nextKeyAt += 125 * millisecond
      }
      record(activity, CapturedFrames.claudeSpinner, at: at)
      if status(activity, at: at + millisecond) != .working { notWorking.append(at) }
    }
    XCTAssertEqual(notWorking.first, nil, "\(notWorking.count) checks not Working")
  }

  /// Up and Down recall earlier prompts: Claude redraws its input, which is echo too.
  func testRecallingPromptsWithArrowKeysLeavesAWaitingPaneWaiting() {
    let activity = waitingPane()
    for (index, key) in ["\u{1B}[A", "\u{1B}OA", "\u{1B}[1;2B"].enumerated() {
      type(activity, key: key, count: 8, from: (20 + 2 * UInt64(index)) * second, every: 200 * millisecond)
    }
    XCTAssertEqual(status(activity, at: 27 * second), .waiting(sinceNanos: 1 * second))
  }

  /// Review 2026-09-30: keys that start with ESC are keys too — Option-as-Meta word moves (`ESC b`,
  /// `ESC f`, ⌥⌫ `ESC DEL`), Esc itself, fn-Delete `ESC [3~`, Page Up/Down, Shift-Tab `ESC [Z`, and
  /// Codex's kitty keyboard mode (`CSI > 7 u`), which sends Ctrl-W and friends as `CSI … u`. The
  /// reviewer's probe: 12 × `ESC b` 90 ms apart flipped a Waiting pane to Working.
  func testKeysThatStartWithEscapeLeaveAWaitingPaneWaiting() {
    let keys = [
      "\u{1B}b", "\u{1B}f", "\u{1B}\u{7F}", "\u{1B}", "\u{1B}[3~", "\u{1B}[5~", "\u{1B}[Z", "\u{1B}[119;5u",
      "\u{1B}[127;3:1u",
    ]
    for key in keys {
      let activity = waitingPane()
      type(activity, key: key, count: 12, from: 20 * second, every: 90 * millisecond)
      XCTAssertEqual(status(activity, at: 22 * second), .waiting(sinceNanos: 1 * second), "key \(key.debugDescription)")
    }
  }

  /// What the terminal itself reports is never a key: device attributes, cursor position, window
  /// size, mode and kitty-flag answers. Sent over and over, none may hide a busy pane's output.
  func testTerminalReportsDoNotHideABusyPanesOutput() {
    let reports = [
      "\u{1B}[?62;22c", "\u{1B}[12;40R", "\u{1B}[8;30;100t", "\u{1B}[?1004;1$y", "\u{1B}[?7u", "\u{1B}[>0;1u",
      "\u{1B}[I", "\u{1B}[O",
    ]
    for report in reports {
      let activity = PaneActivity(launchedAtNanos: 0)
      for tick: UInt64 in 0..<1_200 {
        let at = tick * 16 * millisecond
        activity.recordInput(Data(report.utf8), atNanos: at)
        if tick % 7 == 0 { record(activity, CapturedFrames.claudeSpinner, at: at + millisecond) }
      }
      XCTAssertEqual(status(activity, at: 19 * second), .working, "report \(report.debugDescription)")
    }
  }

  /// Claude tracks every mouse move (DECSET 1003); a mouse moving over a busy pane sends reports ~60
  /// times a second. They are not keys and must not hide its output — SGR reports, nor the older
  /// encoding, whose last byte (the row) can look like an arrow key's.
  func testMouseReportsDoNotHideABusyPanesOutput() {
    let activity = PaneActivity(launchedAtNanos: 0)
    for tick: UInt64 in 0..<1_200 {
      let at = tick * 16 * millisecond
      let report = tick % 2 == 0 ? "\u{1B}[<35;\(10 + tick % 40);5M" : "\u{1B}[MC!A"
      activity.recordInput(Data(report.utf8), atNanos: at)
      if tick % 7 == 0 { record(activity, CapturedFrames.claudeSpinner, at: at + millisecond) }
    }
    XCTAssertEqual(status(activity, at: 19 * second), .working)
  }

  /// The echo window is short: a pane that really starts working after a key (answering "1" to a
  /// permission prompt) still wakes once its output is sustained past the window.
  func testOutputPastTheEchoWindowStillWakesAWaitingPane() {
    let activity = waitingPane()
    let keyAt = 20 * second
    activity.recordInput(Data("1".utf8), atNanos: keyAt)
    let start = keyAt + PaneActivity.quietEchoWindowNanos + 1
    for index: UInt64 in 0..<10 {
      record(activity, CapturedFrames.claudeSpinner, at: start + index * 100 * millisecond)
    }
    XCTAssertEqual(status(activity, at: start + 1 * second), .working)
  }

  func testTypingAtAnIdleShellPromptLeavesItIdle() {
    let activity = waitingPane()
    let last = type(activity, key: "l", echo: "l", count: 20, from: 20 * second, every: 150 * millisecond)
    XCTAssertEqual(status(activity, at: last + millisecond, kind: .shell), .idle(sinceNanos: 1 * second))
  }

  /// Live 2026-09-30: the slowest echo seen was 26 ms (Claude's `/` menu; Codex's are 21–26 ms).
  func testTheEchoWindowsCoverTheSlowestEchoSeen() {
    XCTAssertGreaterThan(PaneActivity.echoWindowNanos, 26 * millisecond)
    XCTAssertGreaterThanOrEqual(PaneActivity.quietEchoWindowNanos, PaneActivity.echoWindowNanos)
  }
}
