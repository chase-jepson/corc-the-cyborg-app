import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// V1l deltas 2–4 (Claude Code 2.1.296, `docs/evidence/v1l-claude-owed-rows-2026-10-09.md`): an auto-continuation
/// folded into a turn is Claude's own; a `/goal` typed at idle names its turn in its output record; an immediate
/// `/goal` Enter typed while busy is never "sent" by the "Goal set" turn Claude runs after it.
final class ClaudeGoalCommandTests: V1lPaneTestCase {
  // MARK: Delta 2 — an auto-continuation folded into a turn is Claude's

  /// ⟲ V1l delta 2: the live "Goal set" folded into the running turn is a `queued_command` with `origin.kind`
  /// "auto-continuation": Claude's own input, as a notification's is. A person's prompt typed while busy says
  /// "human"; one with no origin names no one.
  func testAnAutoContinuationFoldedIntoATurnIsClaudes() throws {
    var record = try V1lFixture.record(run: "L1-live", note: "R1: 'Goal set' absorbed mid-turn")
    let signal = { (record: [String: Any]) in
      try V1lFixture.parse(record).signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind
    }
    XCTAssertEqual(try signal(record), .promptAbsorbed(isAutomatic: true))
    var attachment = try XCTUnwrap(record["attachment"] as? [String: Any])
    for (origin, isAutomatic) in [("human", false), ("task-notification", true), ("peer", true)] {
      attachment["origin"] = ["kind": origin]
      record["attachment"] = attachment
      XCTAssertEqual(try signal(record), .promptAbsorbed(isAutomatic: isAutomatic), origin)
    }
    attachment["origin"] = nil
    record["attachment"] = attachment
    XCTAssertEqual(try signal(record), .promptAbsorbed(isAutomatic: false), "no origin")
  }

  // MARK: Delta 3 — a `/goal` typed at idle names its turn in its output record

  /// ⟲ V1l delta 3 (z1): `/goal <c>` typed at idle. Its `<command-name>` record has no `turnOrigin`: Claude's own.
  /// Its "Goal set" `<local-command-stdout>` record has the prompt id and `turnOrigin` "human": the record of a
  /// command a person typed. One that says Claude (an approved proposal queues the same `/goal`, binary) is a
  /// prompt Claude started; one with no `turnOrigin` stays Claude's own.
  func testAGoalsOutputRecordNamesWhoStartedItsTurn() throws {
    let promptID = "00000000-0000-4000-8000-000000000102"
    let command = try V1lFixture.record(run: "z1-isolated", note: "R1: /goal typed at idle: the command's own record")
    XCTAssertEqual(try V1lFixture.parse(command), .other(type: "user/claude-own"))
    var output = try V1lFixture.record(run: "z1-isolated", note: "R1: 'Goal set' stdout")
    XCTAssertEqual(try V1lFixture.parse(output), .personCommand(promptID: promptID))
    output["turnOrigin"] = "auto_continuation"
    XCTAssertEqual(
      try V1lFixture.parse(output).signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind,
      .automaticPromptRecorded(promptID: promptID))
    output["turnOrigin"] = nil
    XCTAssertEqual(try V1lFixture.parse(output), .other(type: "user/claude-own"))
  }

  /// ⟲ In a pane (z1's shape): the owner's `/goal` Enter is held until a record says who started the turn — and
  /// the output record says the owner did, so the prompt takes the Enter and is proven the owner's at once, not a
  /// second later.
  func testATypedGoalIsTheOwnersAsSoonAsItsOutputRecordLands() throws {
    let folder = try folder()
    let z1 = { (t: TimeInterval) in V1lFixture.z1Spawn.addingTimeInterval(t) }
    var signals = pane(folder, launchedAt: z1(0))
    try hook(folder, ["hook_event_name": "SessionStart", "session_id": "s", "source": "startup"], at: z1(0.234))
    signals = signals.draining(now: z1(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: z1(3.672))
    signals = signals.recordingUserInput(isSubmitKey: true, at: z1(4.475))
    try hook(folder, try V1lFixture.stdin(run: "z1-isolated", event: "UserPromptSubmit", at: 4.502), at: z1(4.502))
    let held = signals.draining(now: z1(4.51))
    signals = held.signals
    XCTAssertFalse(held.events.contains { if case .prompt = $0 { return true } else { return false } }, "held")
    let records = try V1lFixture.records(run: "z1-isolated").filter { ($0["timestamp"] as? String)?.hasPrefix("2026-10-10T01:53:17.472") == true }
    try append(folder, records)
    let recorded = signals.draining(now: z1(4.6))
    let proven = recorded.events.compactMap { event -> String? in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
    XCTAssertEqual(proven, ["00000000-0000-4000-8000-000000000102"])
  }

  // MARK: Delta 4 — an immediate `/goal` Enter typed while busy is never "sent" by the "Goal set" turn

  /// ⟲ V1l delta 4 (z2, zero spend): `/goal <c>` typed while the owner's turn runs fires no `UserPromptSubmit`;
  /// Claude queues "Goal set: <c>" and runs it as its own turn 12 ms after that turn ends — inside the 2 s in
  /// which a submission may take a mid-turn Enter. Its line looks typed; its record (`turnOrigin`
  /// "auto_continuation") says Claude started it. The `/goal` Enter is held for it and given back untaken: the
  /// "Goal set" turn is never the owner's prompt, and the Enter ends as an unseen Enter 2 s after the turn's end.
  func testAnImmediateGoalEnterIsNeverSentByTheGoalSetTurn() throws {
    let folder = try folder()
    let z2 = { (t: TimeInterval) in V1lFixture.z2Spawn.addingTimeInterval(t) }
    var signals = pane(folder, launchedAt: z2(0))
    var events: [PaneSignalEvent] = []
    try hook(folder, ["hook_event_name": "SessionStart", "session_id": "s", "source": "startup"], at: z2(0.215))
    signals = signals.draining(now: z2(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: z2(3.092))
    signals = signals.recordingUserInput(isSubmitKey: true, at: z2(3.594))
    try hook(
      folder,
      ["hook_event_name": "UserPromptSubmit", "session_id": "s", "prompt_id": "00000000-0000-4000-8000-000000000202",
       "prompt": "v1l busy prompt, reply ok"],
      at: z2(3.625))
    try append(folder, [try V1lFixture.record(run: "z2-isolated", note: "the busy turn's typed prompt")])
    let busy = signals.draining(now: z2(3.8))
    (signals, events) = (busy.signals, busy.events)

    signals = signals.recordingUserInput(isSubmitKey: false, at: z2(6.045))
    signals = signals.drainingSpool(now: z2(6.852)).signals
    signals = signals.recordingUserInput(isSubmitKey: true, at: z2(6.852))
    try hook(
      folder,
      ["hook_event_name": "StopFailure", "session_id": "s", "prompt_id": "00000000-0000-4000-8000-000000000202",
       "error": "authentication_failed"],
      at: z2(11.678))
    try hook(folder, try V1lFixture.stdin(run: "z2-isolated", event: "UserPromptSubmit", at: 11.69), at: z2(11.69))
    let fired = signals.draining(now: z2(11.7))
    signals = fired.signals
    events += fired.events
    try append(folder, [try V1lFixture.record(run: "z2-isolated", note: "R1: the stand-alone 'Goal set'")])
    try hook(
      folder,
      ["hook_event_name": "StopFailure", "session_id": "s", "prompt_id": "00000000-0000-4000-8000-000000000203",
       "error": "authentication_failed"],
      at: z2(11.718))
    let recorded = signals.draining(now: z2(11.8))
    signals = recorded.signals
    events += recorded.events
    let later = signals.draining(now: z2(14))
    signals = later.signals
    events += later.events

    let proven = events.compactMap { event -> String? in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
    XCTAssertEqual(Set(proven), ["00000000-0000-4000-8000-000000000202"], "only the owner's typed prompt (line and record)")
    XCTAssertEqual(signals.machine.lastSubmission?.userEnterAt, z2(3.594), "the /goal Enter was sent by no prompt")
    XCTAssertEqual(signals.machine.unsentInput(now: z2(14)), .unseenEnter)
  }
}
