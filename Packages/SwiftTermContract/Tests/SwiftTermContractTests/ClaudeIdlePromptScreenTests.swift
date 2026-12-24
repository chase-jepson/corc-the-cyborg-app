import AgentSignalsCore
import Foundation
import SessionAllocation
import SwiftTerm
import TerminalTheming
import XCTest

/// lane-rsafe against SwiftTerm itself: Claude Code 2.1.300's own output in CommandOS's fullscreen view, from
/// zero-spend captures (AgentSignalsCore's `Fixtures/claude/rsafe-idle-2.1.300/*.pty`: a logged-out CLI in an
/// isolated config dir, one launch per capture, 80x24). Each moment replays into a SwiftTerm terminal read as the
/// App reads its view, and the input box rule (`ScreenEcho.before`) reads it: Claude's empty prompt after a fresh
/// launch and after `--resume` (a Relaunch) reads empty; a typed `x` does not, and erased with Backspace it does
/// again; Claude's trust dialog — where Enter is "No, exit" — never does. The look at the resumed pane's empty
/// prompt is what lets the rotation's handoff request in; the trust dialog's never does.
final class ClaudeIdlePromptScreenTests: XCTestCase {
  private struct Points: Decodable {
    struct Capture: Decodable {
      struct Point: Decodable {
        let screen: String
        let offset: Int
        let before: String
        /// Claude draws this moment on the alternate screen.
        let alternate: Bool
      }

      let capture: String
      let columns: Int
      let rows: Int
      let points: [Point]
    }

    let captures: [Capture]
  }

  private static let folder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SwiftTermContractTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SwiftTermContract
    .deletingLastPathComponent()  // Packages
    .appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/claude/rsafe-idle-2.1.300")

  private static func points() throws -> Points {
    try JSONDecoder().decode(Points.self, from: Data(contentsOf: folder.appendingPathComponent("points.json")))
  }

  /// Every moment's screen, by its name, replayed through SwiftTerm.
  private static func screens() throws -> [String: PaneScreen] {
    var screens: [String: PaneScreen] = [:]
    for capture in try points().captures {
      let bytes = [UInt8](try Data(contentsOf: folder.appendingPathComponent("\(capture.capture).pty")))
      let terminal = HeadlessClaudeScreen(columns: capture.columns, rows: capture.rows)
      var fed = 0
      for point in capture.points {
        terminal.feed(bytes[fed..<point.offset])
        fed = point.offset
        screens[point.screen] = terminal.paneScreen()
      }
    }
    return screens
  }

  private static func before(_ name: String) -> ScreenEcho.Before? {
    switch name {
    case "empty": .empty
    case "notEmpty": .notEmpty
    case "notSeen": .notSeen
    default: nil
    }
  }

  /// ⟲ Each captured moment reads as the capture notes say: the prompt on Claude's alternate screen, the trust
  /// dialog on the main one (the fullscreen view starts once the folder is trusted).
  func testClaude2_1_300sOwnScreensReadAsCaptured() throws {
    let screens = try Self.screens()
    let points = try Self.points().captures.flatMap(\.points)
    XCTAssertEqual(points.count, 7)
    for point in points {
      let screen = try XCTUnwrap(screens[point.screen], point.screen)
      XCTAssertEqual(screen.isAlternateScreen, point.alternate, point.screen)
      XCTAssertEqual(ScreenEcho.before(on: screen), Self.before(point.before), point.screen)
    }
  }

  /// ⟲ Were a later Claude to draw its trust dialog in the fullscreen view, its rows still hold no empty box: the
  /// selected answer ("❯ No, exit") is text after the mark, and no bottom rule closes it.
  func testTheTrustDialogsRowsHoldNoEmptyBoxOnAnyScreen() throws {
    let dialog = try XCTUnwrap(try Self.screens()["trust-dialog"])
    XCTAssertTrue(dialog.rows.contains { $0.contains("No, exit") })
    let fullscreen = PaneScreen(
      rows: dialog.rows, cursorRow: dialog.cursorRow, cursorColumn: dialog.cursorColumn,
      isCursorVisible: dialog.isCursorVisible, isAlternateScreen: true)
    XCTAssertNotEqual(ScreenEcho.before(on: fullscreen), .empty)
    for row in dialog.rows.indices {
      let caret = PaneScreen(
        rows: dialog.rows, cursorRow: row, cursorColumn: 2, isCursorVisible: true, isAlternateScreen: true)
      XCTAssertNotEqual(ScreenEcho.before(on: caret), .empty, "the caret on row \(row)")
    }
  }

  /// ⟲ The resumed pane at its empty prompt — signals: its `SessionStart(resume)` alone, as 2.1.300 sent at the
  /// capture and in the headed QA — takes the rotation's handoff request on the look at that screen. With the
  /// owner's `x` in the box it holds; erased, it goes. The trust dialog's screen never lets a write in.
  func testTheResumedPanesOwnScreenDecidesTheHandoffRequest() throws {
    let screens = try Self.screens()
    let origin = Date(timeIntervalSince1970: 1_791_413_000)
    let at = { (seconds: TimeInterval) in origin.addingTimeInterval(seconds) }
    let resumed = AgentInputStateMachine(subscription: .claudePersonal, generation: 2)
      .applying(AgentSignal(generation: 2, at: at(1), kind: .sessionStarted(.resume)))
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h❯ ".utf8), at: at(2))
    func holds(_ machine: AgentInputStateMachine, _ screen: String, at seconds: TimeInterval) throws -> [InjectionHold] {
      let look = ClaudeBoxLook(on: try XCTUnwrap(screens[screen], screen), at: at(seconds - 0.05))
      return machine.injectionVerdict(
        for: .handoffRequest, now: at(seconds),
        context: VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look)).holds
    }
    XCTAssertEqual(try holds(resumed, "resume-idle", at: 8), [])
    XCTAssertEqual(try holds(resumed, "trust-dialog", at: 8), [.firstTurnPending])
    let typed = resumed.recordingUserInput(at: at(9), isSubmitKey: false, isTextEdit: true)
    XCTAssertEqual(try holds(typed, "resume-typed-x", at: 11), [.firstTurnPending, .userTyping])
    let erased = typed.recordingUserInput(at: at(10.5), isSubmitKey: false, isTextEdit: true)
    XCTAssertEqual(try holds(erased, "resume-erased", at: 12), [])
  }
}
