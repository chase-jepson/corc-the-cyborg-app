import TerminalCore
import XCTest

@testable import SessionPaneCore

enum PTYTerminationFixture {
  static func exit(_ code: Int32) -> PTYTermination {
    PTYTermination(reason: .exit, status: code, readOutcome: .cleanEOF)
  }

  static func signal(_ number: Int32) -> PTYTermination {
    PTYTermination(reason: .uncaughtSignal, status: number, readOutcome: .slaveClosed)
  }
}

final class PaneActivityTests: XCTestCase {
  func testRecordsLatestOutputAndExit() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordOutput(atNanos: 200)
    activity.recordOutput(atNanos: 300)
    activity.recordExit(.code(0), atNanos: 400)
    XCTAssertEqual(
      activity.snapshot(),
      PaneActivitySnapshot(launchedAtNanos: 100, lastOutputAtNanos: 300, exit: .code(0), exitedAtNanos: 400))
  }

  func testOutputNeverMovesBackwards() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordOutput(atNanos: 300)
    activity.recordOutput(atNanos: 200)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 300)
  }

  func testFirstExitWins() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordExit(.code(3), atNanos: 400)
    activity.recordExit(.unknown, atNanos: 500)
    XCTAssertEqual(activity.snapshot().exit, .code(3))
    XCTAssertEqual(activity.snapshot().exitedAtNanos, 400)
  }

  // M1: a resize makes the child redraw (SIGWINCH) — that output is not the agent working.
  func testOutputJustAfterAResizeIsNotActivity() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordResize(atNanos: 1_000)
    activity.recordOutput(atNanos: 1_000 + PaneActivity.resizeRedrawWindowNanos)
    XCTAssertNil(activity.snapshot().lastOutputAtNanos)
  }

  func testOutputAfterTheRedrawWindowIsActivity() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordResize(atNanos: 1_000)
    activity.recordOutput(atNanos: 1_001 + PaneActivity.resizeRedrawWindowNanos)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 1_001 + PaneActivity.resizeRedrawWindowNanos)
  }

  func testOutputBeforeAResizeStillCounts() {
    let activity = PaneActivity(launchedAtNanos: 100)
    activity.recordOutput(atNanos: 500)
    activity.recordResize(atNanos: 1_000)
    activity.recordOutput(atNanos: 1_100)
    XCTAssertEqual(activity.snapshot().lastOutputAtNanos, 500)
  }

  func testRedrawWindowIsOneSecond() {
    XCTAssertEqual(PaneActivity.resizeRedrawWindowNanos, 1_000_000_000)
  }
}
