import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1j delta 2: Claude gives a turn ONE prompt id, so a prompt signal is read by its turn's id
/// (`ClaudePromptTurns`): a turn start, a prompt that came mid-turn, a turn start's second report, or a
/// record saying Claude started a turn its line read as typed.
final class ClaudePromptTurnsTests: XCTestCase {
  private func typed(_ id: String, at seconds: TimeInterval) -> AgentSignal {
    signal(.promptSubmitted(promptID: id, markers: ["0123456789abcdef"]), at: seconds)
  }

  private func notification(_ id: String, at seconds: TimeInterval) -> AgentSignal {
    signal(.automaticPrompt(promptID: id), at: seconds)
  }

  private func record(_ id: String, at seconds: TimeInterval) -> AgentSignal {
    signal(.automaticPromptRecorded(promptID: id), at: seconds)
  }

  private func midTurn(_ id: String, at seconds: TimeInterval, markers: [String] = [], isAutomatic: Bool) -> ClaudePromptTurns.Reading {
    .midTurn(signal(.midTurnPrompt(promptID: id, markers: markers, isAutomatic: isAutomatic), at: seconds))
  }

  /// ⟲ A line with the open turn's id came mid-turn, typed or a notification; a fresh id starts a turn.
  func testALineWithTheOpenTurnsIDCameMidTurn() {
    var turns = ClaudePromptTurns()
    XCTAssertEqual(turns.reading(typed("p0", at: 1)), .apply(typed("p0", at: 1)))
    XCTAssertEqual(turns.reading(typed("p0", at: 2)), midTurn("p0", at: 2, markers: ["0123456789abcdef"], isAutomatic: false))
    XCTAssertEqual(turns.reading(notification("p0", at: 3)), midTurn("p0", at: 3, isAutomatic: true))
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p0")), at: 4), promptID: "p0")
    XCTAssertEqual(turns.reading(notification("p1", at: 5)), .apply(notification("p1", at: 5)))
    XCTAssertEqual(turns.reading(notification("p1", at: 6)), midTurn("p1", at: 6, isAutomatic: true))
  }

  /// ⟲ A turn's own line read after its record (which started it) is its second report; the next line with
  /// its id came mid-turn.
  func testALineReadAfterItsRecordIsItsSecondReport() {
    var turns = ClaudePromptTurns()
    XCTAssertEqual(turns.reading(record("p0", at: 1)), .apply(record("p0", at: 1)))
    XCTAssertEqual(turns.reading(typed("p0", at: 1.03)), .secondReport)
    XCTAssertEqual(turns.reading(notification("p0", at: 2)), midTurn("p0", at: 2, isAutomatic: true))
  }

  /// ⟲ The record of a line read as typed says Claude started it: once, with the line's time and whether its
  /// turn still runs. A record of a line read as a notification is its second report.
  func testARecordOfATypedReadingSaysClaudeStartedIt() {
    var turns = ClaudePromptTurns()
    _ = turns.reading(typed("p0", at: 1))
    XCTAssertEqual(turns.reading(record("p0", at: 0.98)), .startedByClaude(record("p0", at: 0.98), startedAt: Clock.at(1), isOpen: true))
    XCTAssertEqual(turns.reading(record("p0", at: 0.98)), .secondReport)
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p0")), at: 2), promptID: "p0")
    _ = turns.reading(typed("p1", at: 3))
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p1")), at: 4), promptID: "p1")
    XCTAssertEqual(turns.reading(record("p1", at: 2.98)), .startedByClaude(record("p1", at: 2.98), startedAt: Clock.at(3), isOpen: false))
    _ = turns.reading(notification("p2", at: 5))
    XCTAssertEqual(turns.reading(record("p2", at: 4.98)), .secondReport)
  }

  /// ⟲ The open turn runs on through a turn end that is not its own: a failure record read late, stamped
  /// before it started, or a `Stop` naming another turn. Its next notification still came mid-turn.
  func testATurnEndNotItsOwnKeepsTheTurnOpen() {
    var turns = ClaudePromptTurns()
    _ = turns.reading(typed("p0", at: 1))
    turns.noting(signal(.turnFailed(TurnFailure(error: "invalid_request", kind: .other)), at: 2), promptID: "p0")
    _ = turns.reading(typed("p1", at: 3))
    turns.noting(signal(.turnFailed(TurnFailure(error: "invalid_request", kind: .other)), at: 2), promptID: nil)
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p0")), at: 4), promptID: "p0")
    XCTAssertEqual(turns.reading(notification("p1", at: 5)), midTurn("p1", at: 5, isAutomatic: true))
    turns.noting(signal(.sessionStarted(.compact), at: 6), promptID: nil)
    XCTAssertEqual(turns.reading(notification("p1", at: 7)), midTurn("p1", at: 7, isAutomatic: true))
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p1")), at: 8), promptID: "p1")
    XCTAssertEqual(turns.reading(notification("p1", at: 9)), .secondReport, "its turn is over")
  }

  /// ⟲ A line with a started id whose turn is over: a typed one starts a turn again (fail closed — the pane
  /// holds); a notification is a duplicate.
  func testALineOfATurnThatIsOverStartsOneOnlyWhenTyped() {
    var turns = ClaudePromptTurns()
    _ = turns.reading(typed("p0", at: 1))
    turns.noting(signal(.turnEnded(TurnEnd(promptID: "p0")), at: 2), promptID: "p0")
    XCTAssertEqual(turns.reading(typed("p0", at: 3)), .apply(typed("p0", at: 3)))
    XCTAssertEqual(turns.reading(notification("p0", at: 4)), midTurn("p0", at: 4, isAutomatic: true))
  }

  /// ⟲ A record of a turn that started before the open one (read late) never takes the open one's place: a
  /// notification with the open turn's id still came mid-turn.
  func testALateRecordNeverDisplacesTheOpenTurn() {
    var turns = ClaudePromptTurns()
    _ = turns.reading(typed("p1", at: 3))
    XCTAssertEqual(turns.reading(record("p-tn", at: 2)), .apply(record("p-tn", at: 2)))
    XCTAssertEqual(turns.reading(notification("p1", at: 4)), midTurn("p1", at: 4, isAutomatic: true))
  }
}
