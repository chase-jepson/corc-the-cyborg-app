import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-mark8 item 1: a hook line carries when Corc's helper was born (`born`) beside when it was written (`at`). The turn windows go by the birth; every other rule of the pane goes
/// by the write time, as before.
final class HookBirthWindowsTests: XCTestCase {
  private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }

  private let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)

  /// One hook line as the helper writes it: written at `written`, its helper born at `born`.
  private func line(_ stdin: [String: Any], written: TimeInterval, born: TimeInterval?) throws -> ClaudeHookEvent {
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let line = ClaudeHookProjection.line(
      stdin: data, event: stdin["hook_event_name"] as? String ?? "", agent: "agent-1", generation: 1, at: at(written), born: born.map(at))
    guard case .hook(let event) = reader.read(line: line.dropLast(), now: at(written)) else { throw XCTSkip("not a hook line") }
    return event
  }

  private func prompt(written: TimeInterval, born: TimeInterval?) throws -> ClaudeHookEvent {
    try line(["hook_event_name": "UserPromptSubmit", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "prompt_id": "p1", "prompt": "go"],
      written: written, born: born)
  }

  private func stop(written: TimeInterval, born: TimeInterval?) throws -> ClaudeHookEvent {
    try line(["hook_event_name": "Stop", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "prompt_id": "p1",
      "last_assistant_message": "Done.", "background_tasks": []], written: written, born: born)
  }

  private func tool(_ name: String, written: TimeInterval, born: TimeInterval?) throws -> ClaudeHookEvent {
    try line(["hook_event_name": name, "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "tool_name": "Bash"], written: written, born: born)
  }

  /// ⟲ The line keeps the helper's birth and reads back with it. A birth after the line was written is no birth of that helper: none is kept, and the line is placed by when it
  /// was written. One long before it is kept (lane-mark12 item 4): a Mac that slept between the two.
  func testALineKeepsItsHelpersBirth() throws {
    XCTAssertEqual(try stop(written: 43, born: 40).bornAt, at(40))
    XCTAssertEqual(try stop(written: 43, born: 40).at, at(43))
    XCTAssertEqual(try stop(written: 43, born: 43).bornAt, at(43))
    XCTAssertNil(try stop(written: 43, born: nil).bornAt, "an older helper's line")
    XCTAssertNil(try stop(written: 43, born: 43.5).bornAt, "after it was written")
    XCTAssertEqual(try stop(written: 100, born: 39).bornAt, at(39), "more than a minute before")
    XCTAssertEqual(try stop(written: 100, born: 40.5).bornAt, at(40.5), "just under a minute before")
    XCTAssertEqual(ClaudeHookEvent.bornAt(.number(at(41).timeIntervalSince1970), writtenAt: at(43)), at(41))
    XCTAssertNil(ClaudeHookEvent.bornAt(.string("\(at(41).timeIntervalSince1970)"), writtenAt: at(43)))
    XCTAssertNil(ClaudeHookEvent.bornAt(.number(.infinity), writtenAt: at(43)))
  }

  /// ⟲ lane-mark12 item 4 (review-mark3 R5-6), mutant "a birth more than a minute before its line is none": the Mac slept for 2 hours between the Stop batch's fork and Corc's
  /// helper's write. The line keeps its birth, so the turn ends at 40 and its stamp reaches a quarter second: the owner's Stop hook born with it (40.01) is a hook of the CLI's
  /// own. Dropped, the window ended at the wake time with a second's reach, and the owner's Stop hook sat inside the turn as the agent's work.
  func testBornSurvivesATwoHourSleep() throws {
    let lines = [try prompt(written: 10.05, born: 10), try stop(written: 40 + 2 * 3_600, born: 40)]
    let machine = lines.reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.notingHookRun($1).applying($1.signal) }
    let turns = machine.turnWindows

    XCTAssertEqual(turns.lastEnd, at(40))
    XCTAssertEqual(turns.windows.last?.isEndBorn, true)
    XCTAssertEqual(turns.place(at(40.01), reach: AgentTurnWindows.claudeHookReach), .hook)
    XCTAssertEqual(turns.place(at(30), reach: AgentTurnWindows.claudeHookReach), .turn)
  }

  /// ⟲ Mutant "the windows go by the write time": a turn whose prompt helper was born at 10 and whose `Stop` helper was born at 40 but wrote 3 s late runs from 10 to 40, with its
  /// Bash call placed by its helpers' births too. The pane's own state keeps the write times: its clean turn end, its prompt, its phase.
  func testTheWindowsGoByEachHelpersBirth() throws {
    let lines = [
      try prompt(written: 10.4, born: 10), try tool("PreToolUse", written: 22, born: 20), try tool("PostToolUse", written: 23.5, born: 21),
      try stop(written: 43, born: 40),
    ]
    let machine = lines.reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1.signal) }

    XCTAssertEqual(machine.turnWindows.windows, [
      AgentTurnWindows.Window(start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(20), end: at(21))], isEndBorn: true),
    ])
    XCTAssertEqual(machine.lastCleanTurnEndAt, at(43))
    XCTAssertEqual(machine.lastPromptSubmittedAt, at(10.4))
  }

  /// ⟲ lane-mark11 item 1, mutant "no first activity": the session's first turn activity is its first prompt's helper birth, never its `SessionStart` or a notification. It never
  /// moves later: a second turn, or 60 more turns that drop the first window, leave it as it was. Corc's own run at a turn's event counts too, before its signal is applied.
  func testTheFirstTurnActivityIsTheFirstPromptsBirthForGood() throws {
    let session = try line(
      ["hook_event_name": "SessionStart", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "source": "startup"], written: 1.2, born: 1)
    let idle = try line(
      ["hook_event_name": "Notification", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "notification_type": "idle_prompt", "message": "waiting"],
      written: 3.2, born: 3)
    var machine = [session, idle].reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.notingHookRun($1).applying($1.signal) }
    XCTAssertNil(machine.turnWindows.firstActivity, "a session's start and a notification are no turn")

    let first = try prompt(written: 10.4, born: 10)
    machine = machine.notingHookRun(first)
    XCTAssertEqual(machine.turnWindows.firstActivity, at(10), "Corc's own run at the prompt, before its signal")
    machine = machine.applying(first.signal).applying(try stop(written: 43, born: 40).signal)
    for turn in 1...60 {
      machine = machine.applying(try prompt(written: 100 + Double(turn) * 10, born: 100 + Double(turn) * 10).signal)
        .applying(try stop(written: 105 + Double(turn) * 10, born: 105 + Double(turn) * 10).signal)
    }
    XCTAssertNotNil(machine.turnWindows.recordedSince, "older turns were dropped")
    XCTAssertEqual(machine.turnWindows.firstActivity, at(10))
    XCTAssertEqual(AgentTurnWindows.none.firstActivity, nil)
  }

  /// ⟲ A line an older helper wrote carries no birth: the windows go by when it was written, as before.
  func testALineWithNoBirthIsPlacedByItsWriteTime() throws {
    let machine = [try prompt(written: 10.4, born: nil), try stop(written: 43, born: nil)]
      .reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1.signal) }
    XCTAssertEqual(machine.turnWindows.windows, [AgentTurnWindows.Window(start: at(10.4), end: at(43))])
  }
}
