import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-cx3 S3: a Codex `/goal` or `/compact` the owner types records no prompt, so its Enter turned into
/// a dud draft, and writes and rotations held saying "You typed… waits until you send it" — untrue. The
/// tracker keeps an Enter no prompt record took, with nothing typed after it, apart from typed text: it
/// still holds (CommandOS can't see what went in), with words that say so. When unsure, it is a draft. A
/// Codex `/goal` holds nothing: its `user.goal` item takes the Enter (lane-c0b3 delta 4).
final class UnseenEnterTests: XCTestCase {
  private func verdict(_ machine: AgentInputStateMachine, now: Date) -> InjectionVerdict {
    machine.injectionVerdict(for: .message, now: now, context: openContext())
  }

  // MARK: The live C0b2 /compact turn

  /// A Codex machine fed `lines` as the pane's rollout reader would.
  private func codex(_ lines: [Data], into machine: AgentInputStateMachine? = nil) -> AgentInputStateMachine {
    let signals = lines.compactMap { line in
      CodexRolloutRecordParser.parse(line: line).signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    return (machine ?? AgentInputStateMachine(subscription: .codexPersonal, generation: 1)).applying(signals)
  }

  private func time(_ line: Data) throws -> Date {
    try XCTUnwrap(CodexRolloutRecordParser.parse(line: line).at)
  }

  /// ⟲ The owner types `/compact` and Enter at the prompt (codex-cli 0.161.0, C0b2 T5): no prompt record,
  /// a compaction turn, its end. Writes still hold, and say what happened — not "you typed during the
  /// last turn".
  func testTheLiveCompactTurnHoldsAsAnUnseenEnter() throws {
    let before = codex(try C0b2Fixture.records(session: "A", turns: ["launch", "T1", "T2", "T3", "T4"]))
    let compaction = try C0b2Fixture.records(session: "A", turns: ["T5"])
    let started = try time(try XCTUnwrap(compaction.first))
    let typed = before
      .recordingUserInput(at: started.addingTimeInterval(-1.2), isSubmitKey: false)
      .recordingUserInput(at: started.addingTimeInterval(-1), isSubmitKey: true)
    let ended = codex(compaction, into: typed)
    let now = try time(try XCTUnwrap(compaction.last)).addingTimeInterval(30)

    let holds = verdict(ended, now: now).holds
    XCTAssertTrue(holds.contains(.unseenEnter), "\(holds)")
    XCTAssertFalse(holds.contains(.userDraft) || holds.contains(.userTyping), "\(holds)")
    XCTAssertEqual(ended.unsentInput(now: now), .unseenEnter)
    XCTAssertTrue(ended.hasUnsentDraft, "fail safe: it still holds a retire")
  }

  // MARK: The live C0b3 /goal (codex-cli 0.161.0, docs/evidence/codex-0161-probe2 G1)

  /// The owner's `/goal` Enter at 8.424 s, then what Codex wrote: the `user.goal` item outside any turn
  /// (8.589), `thread_goal_updated` (8.595), the goal turn (root = turn, 8.602) whose only input is Codex's
  /// `goal.internal_context` item (9.231). The probe2 fixture's rows 1, 3, 4, 5 and 12, in the rollout's own
  /// shape (the fixture flattens it); times are the fixture's `t` after a fixed origin.
  private let goalOrigin = Date(timeIntervalSince1970: 1_791_523_800)
  private let goalRecords = [
    #"{"timestamp": "2026-10-09T05:30:08.589Z", "type": "session_meta", "payload": {"id": "00000000-0000-4000-8000-000000c0b300", "cli_version": "0.161.0", "source": "cli", "originator": "codex-tui"}}"#,
    #"{"timestamp": "2026-10-09T05:30:08.589Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<codex_internal_context source=\"user_goal\">\nUser set the goal: \"Reply with the single word OK, then call update_goal to mark this goal complete.\"\nUser set goal status: \"active\".\n</codex_internal_context>"}], "internal_chat_message_metadata_passthrough": {"turn_id": "auto-compact-0", "content_item_kinds": ["user.goal"]}}}"#,
    #"{"timestamp": "2026-10-09T05:30:08.595Z", "type": "event_msg", "payload": {"type": "thread_goal_updated", "threadId": "00000000-0000-4000-8000-000000c0b300", "goal": {"threadId": "00000000-0000-4000-8000-000000c0b300", "objective": "Reply with the single word OK, then call update_goal to mark this goal complete.", "status": "active", "tokensUsed": 0, "timeUsedSeconds": 0, "createdAt": 1791523808, "updatedAt": 1791523808}}}"#,
    #"{"timestamp": "2026-10-09T05:30:08.602Z", "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b301", "root_turn_id": "00000000-0000-4000-8000-000000c0b301", "started_at": 1791523808, "model_context_window": 258400, "collaboration_mode_kind": "default"}}"#,
    #"{"timestamp": "2026-10-09T05:30:09.231Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>"}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b301", "content_item_kinds": ["goal.internal_context"]}}}"#,
  ].map { Data($0.utf8) }

  /// `/goal …` typed, then its Enter at `seconds`.
  private func typedGoal(enterAt seconds: TimeInterval = 8.424) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .recordingUserInput(at: goalOrigin.addingTimeInterval(seconds - 0.5), isSubmitKey: false)
      .recordingUserInput(at: goalOrigin.addingTimeInterval(seconds), isSubmitKey: true)
  }

  /// ⟲ (lane-c0b3 delta 4) The `user.goal` item after the owner's Enter says a goal command took it, as a
  /// prompt record would: nothing is unsent, during the goal turn and long after its Enter's window.
  func testTheLiveGoalCommandTakesTheEnter() {
    let goal = codex(goalRecords, into: typedGoal())
    for seconds in [9.3, 12.0, 60.0] {
      let now = goalOrigin.addingTimeInterval(seconds)
      XCTAssertNil(goal.unsentInput(now: now), "at \(seconds) s")
      let holds = verdict(goal, now: now).holds
      XCTAssertFalse(holds.contains(.unseenEnter) || holds.contains(.userTyping) || holds.contains(.userDraft), "\(holds)")
    }
    XCTAssertFalse(goal.hasUnsentDraft)
    XCTAssertEqual(goal.state, .working, "the goal turn runs")
  }

  /// ⟲ The `user.goal` item is the one that takes it: Codex writes one for every goal change the owner
  /// makes — `/goal clear`, pause and resume too (source) — while `thread_goal_updated` comes 6 ms after a
  /// set's item, so counting both would take a second Enter.
  func testTheUserGoalItemTakesTheEnter() {
    let item = codex([goalRecords[0], goalRecords[1]], into: typedGoal())
    XCTAssertNil(item.unsentInput(now: goalOrigin.addingTimeInterval(30)))
    let event = codex([goalRecords[0], goalRecords[2]], into: typedGoal())
    XCTAssertEqual(event.unsentInput(now: goalOrigin.addingTimeInterval(30)), .unseenEnter)
  }

  /// ⟲ One `/goal` takes one Enter, its own: an Enter after it, which no record took, still holds (the
  /// goal turn runs, so it is a queued Enter: a draft).
  func testOneGoalCommandTakesOneEnter() {
    let goal = codex(goalRecords, into: typedGoal())
      .recordingUserInput(at: goalOrigin.addingTimeInterval(9), isSubmitKey: true)
    XCTAssertEqual(goal.unsentInput(now: goalOrigin.addingTimeInterval(30)), .draft)
  }

  /// ⟲ Text typed after the goal command is a draft.
  func testTextTypedAfterTheGoalCommandIsADraft() {
    let typedAfter = codex(goalRecords, into: typedGoal()).recordingUserInput(
      at: goalOrigin.addingTimeInterval(20), isSubmitKey: false)
    XCTAssertEqual(typedAfter.unsentInput(now: goalOrigin.addingTimeInterval(30)), .draft)
  }

  /// ⟲ The tap may report the Enter after the record was read: it is still the goal command's, as a late
  /// Enter is a prompt's.
  func testAnEnterReportedAfterTheRecordIsTaken() {
    let typed = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .recordingUserInput(at: goalOrigin.addingTimeInterval(7.9), isSubmitKey: false)
    let goal = codex(goalRecords, into: typed).recordingUserInput(at: goalOrigin.addingTimeInterval(8.424), isSubmitKey: true)
    XCTAssertNil(goal.unsentInput(now: goalOrigin.addingTimeInterval(30)))
  }

  /// ⟲ An Enter older than the window before the record is not the goal command's: it stays unseen.
  func testAGoalRecordLongAfterAnEnterDoesNotTakeIt() {
    let goal = codex(goalRecords, into: typedGoal(enterAt: 5))
    XCTAssertEqual(goal.unsentInput(now: goalOrigin.addingTimeInterval(30)), .unseenEnter)
  }

  // MARK: review-pol2 MF-G — a goal item takes only the Enter just before it

  /// ⟲ A turn runs; Chase types, and an Enter at 6 s accepts a completion (the text stays). A goal item a
  /// minute later with no Enter of its own — a goal status change, another client, a missed tap — must
  /// not take that Enter, whose mid-turn window lasts until the turn ends: the draft still holds.
  func testAGoalItemNeverTakesAnOlderMidTurnEnter() {
    let typed = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(signal(.turnStarted(turnID: "T1"), at: 0))
      .recordingUserInput(at: Clock.at(5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
    XCTAssertEqual(typed.unsentInput(now: Clock.at(60)), .draft, "the completion Enter holds")
    let after = typed.applying(signal(.goalCommand, at: 60))
    XCTAssertEqual(after.unsentInput(now: Clock.at(61)), .draft, "the goal item took an Enter 54 s older")
  }

  /// ⟲ The same at an idle prompt: the Enter lapsed long before the item, and still holds as unseen.
  func testAGoalItemNeverTakesAnOlderIdleEnter() {
    let typed = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying([signal(.turnStarted(turnID: "T1"), at: 0), signal(.turnEnded(TurnEnd(turnID: "T1")), at: 1)])
      .recordingUserInput(at: Clock.at(5), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
    let after = typed.applying(signal(.goalCommand, at: 60))
    XCTAssertEqual(after.unsentInput(now: Clock.at(61)), .unseenEnter)
  }

  /// ⟲ Of the Enters in the 2 s before it, the item takes the newest — the `/goal`'s own, which submitted
  /// the whole box — never an older one first (a mid-turn Enter stays fresh for a long time).
  func testAGoalItemTakesTheNewestEnterBeforeIt() {
    let typed = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(signal(.turnStarted(turnID: "T1"), at: 0))
      .recordingUserInput(at: Clock.at(58.3), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(59), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(59.8), isSubmitKey: true)
    let after = typed.applying(signal(.goalCommand, at: 60))
    XCTAssertNil(after.unsentInput(now: Clock.at(61)), "the /goal's Enter sent the box")
    let single = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(signal(.turnStarted(turnID: "T1"), at: 0))
      .recordingUserInput(at: Clock.at(40), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(59), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(59.8), isSubmitKey: true)
      .applying(signal(.goalCommand, at: 60))
    XCTAssertNil(single.unsentInput(now: Clock.at(61)))
  }

  /// ⟲ (review-pol2 MF-G) The Enters before the one a goal item took go with it: an older mid-turn Enter
  /// (a completion, its box sent by the `/goal`) is never taken first in first out by the next prompt
  /// record in place of that prompt's own Enter, which would then hold for nothing.
  func testTheEntersBeforeAGoalCommandGoWithIt() {
    let steered = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(signal(.turnStarted(turnID: "T1"), at: 0))
      .recordingUserInput(at: Clock.at(50), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(59), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(59.8), isSubmitKey: true)
      .applying(signal(.goalCommand, at: 60))
      .recordingUserInput(at: Clock.at(69), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(69.9), isSubmitKey: true)
      .applying(signal(.promptRecorded(markers: []), at: 70))
    XCTAssertEqual(steered.lastSubmission?.userEnterAt, Clock.at(69.9), "the steer took its own Enter")
    XCTAssertNil(steered.unsentInput(now: Clock.at(200)))
  }

  /// The parser's word for the owner's goal item; the goal turn's own item stays Codex's context.
  func testTheParserReadsBothGoalRecords() {
    let records = goalRecords.map { CodexRolloutRecordParser.parse(line: $0).record }
    XCTAssertEqual(records[1], .goalCommand)
    XCTAssertEqual(records[2], .other(type: "event_msg/thread_goal_updated"))
    // An objective over 700 bytes is `user.goal.omitted` (source); a typed prompt is never a goal command.
    for (kinds, expected) in [(#"["user.goal.omitted"]"#, true), (#"["user.text"]"#, false), (#"["user.text", "user.goal"]"#, false)] {
      let line = goalRecords[1].replacing(Data(#"["user.goal"]"#.utf8), with: Data(kinds.utf8))
      XCTAssertEqual(CodexRolloutRecordParser.parse(line: line).record == .goalCommand, expected, kinds)
    }
    XCTAssertEqual(records[4], .userMessage(text: "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>", isContextItem: true))
  }

  // MARK: The rule

  /// ⟲ An Enter at the prompt that no submission took, nothing typed after it: an unseen Enter, once its
  /// window is over — even with no later event to expire it.
  func testALapsedEnterWithNothingAfterItIsAnUnseenEnter() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(6.5), isSubmitKey: true)
    XCTAssertEqual(verdict(machine, now: Clock.at(7)).holds, [.userTyping], "still in its window: unsure")
    XCTAssertEqual(machine.unsentInput(now: Clock.at(7)), .draft)
    XCTAssertEqual(verdict(machine, now: Clock.at(9)).holds, [.unseenEnter])
    XCTAssertEqual(machine.unsentInput(now: Clock.at(9)), .unseenEnter)
  }

  /// ⟲ A real draft typed after an unseen Enter stays a draft.
  func testADraftTypedAfterAnUnseenEnterStaysADraft() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(9), isSubmitKey: false)
    XCTAssertEqual(verdict(machine, now: Clock.at(12)).holds, [.userTyping])
    XCTAssertEqual(machine.unsentInput(now: Clock.at(12)), .draft)
  }

  /// ⟲ A second Enter still in its window leaves it unsure: a draft.
  func testAnEnterStillInItsWindowIsADraft() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(9), isSubmitKey: true)
    XCTAssertEqual(machine.unsentInput(now: Clock.at(10)), .draft)
    XCTAssertEqual(machine.unsentInput(now: Clock.at(12)), .unseenEnter)
  }

  /// ⟲ A queued Enter (typed during a turn) has no window until that turn ends: a draft until then.
  func testAQueuedEnterIsADraftUntilItsTurnEnds() {
    let working = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(promptIn, at: 6))
      .recordingUserInput(at: Clock.at(7), isSubmitKey: true)
    XCTAssertEqual(working.unsentInput(now: Clock.at(60)), .draft)
    let ended = working.applying(signal(cleanStop, at: 70))
    XCTAssertEqual(ended.unsentInput(now: Clock.at(71)), .draft)
    XCTAssertEqual(ended.unsentInput(now: Clock.at(73)), .unseenEnter)
  }

  /// ⟲ The owner's next prompt clears it.
  func testTheNextPromptClearsIt() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
      .recordingUserInput(at: Clock.at(20), isSubmitKey: false)
      .recordingUserInput(at: Clock.at(21), isSubmitKey: true)
      .applying([signal(promptIn, at: 21.2), signal(cleanStop, at: 25)])
    XCTAssertNil(machine.unsentInput(now: Clock.at(30)))
    XCTAssertTrue(verdict(machine, now: Clock.at(30)).isAllowed)
  }

  /// An exited CLI took its prompt with it.
  func testAnExitedSessionHasNothingUnsent() {
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .recordingUserInput(at: Clock.at(6), isSubmitKey: true)
      .applying(signal(.sessionEnded(reason: nil), at: 7))
    XCTAssertNil(machine.unsentInput(now: Clock.at(30)))
  }

  /// The words: plain, and they say the Enter, not typed text.
  func testTheHoldSaysWhatHappened() {
    XCTAssertEqual(
      InjectionHold.unseenEnter.text,
      "You pressed Enter, and Corc couldn't see a prompt go in — a / command, or a completion? Corc waits for your next prompt.")
  }
}
