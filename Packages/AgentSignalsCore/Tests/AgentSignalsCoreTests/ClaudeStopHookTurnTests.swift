import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// V1l R1, delta 1 (Claude Code 2.1.296, `docs/evidence/v1l-claude-owed-rows-2026-10-09.md`): live, an active
/// `/goal`'s own Stop hook refused the first `Stop` of the kickoff turn (`stop_hook_active` false); its judge decided
/// 1.54 s later (an `isMeta` "Stop hook feedback:" record with the turn's prompt id), and the SAME turn went on 5.1 s
/// after the `Stop` — more tool hooks, the queued "Goal set" folded in, a second `Stop` (`stop_hook_active` true) — and
/// only then `turn_duration`. A Claude `Stop` is passed on only once its turn's end is confirmed
/// (`ClaudeStopConfirmation`). Also item 5, a check: a bash-mode turn.
final class ClaudeStopHookTurnTests: V1lPaneTestCase {
  /// The live run up to the first `Stop`: the kickoff (argv, no key), its record; `/goal <c>` typed and sent while
  /// it ran (no `UserPromptSubmit`: "Goal set" is queued, the goal's records filed under the kickoff's id); the
  /// first `Stop` and its reply's record. `transcript`: the records are written too (else the reader is behind).
  private func liveUntilTheFirstStop(_ folder: TempFolder, transcript: Bool = true) throws -> AgentPaneSignals {
    var signals = pane(folder, launchedAt: V1lFixture.live(0.5))
    try liveHook(folder, "SessionStart", at: 0.946, ["source": "startup"])
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "UserPromptSubmit", at: 1.127), at: V1lFixture.live(1.127))
    let kickoff = try V1lFixture.records(run: "L1-live").filter { ($0["promptSource"] as? String) == "typed" }
    if transcript { try append(folder, kickoff) }
    signals = signals.draining(now: V1lFixture.live(1.2)).signals
    for (index, _) in "/goal The assistant ran".enumerated() {
      signals = signals.recordingUserInput(isSubmitKey: false, at: V1lFixture.live(2.857 + Double(index) * 0.01))
    }
    signals = signals.drainingSpool(now: V1lFixture.live(3.164)).signals
    signals = signals.recordingUserInput(isSubmitKey: true, at: V1lFixture.live(3.164))
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "Stop", at: 9.718), at: V1lFixture.live(9.718))
    if transcript { try append(folder, [try V1lFixture.record(run: "L1-live", note: "turn 1's reply")]) }
    return signals
  }

  /// The live run from the turn's work going on to its second `Stop` (no `turn_duration` yet), or up to its dialog.
  private func liveTheTurnGoesOn(_ folder: TempFolder, throughTheSecondStop: Bool = true) throws {
    try liveHook(folder, "PreToolUse", at: 15.386, ["prompt_id": V1lFixture.kickoffID, "tool_name": "Bash"])
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "UserPromptSubmit", at: 15.471), at: V1lFixture.live(15.471))
    try liveHook(folder, "PreToolUse", at: 17.771, ["prompt_id": V1lFixture.kickoffID, "tool_name": "Bash"])
    try liveHook(folder, "PostToolUse", at: 18.183, ["prompt_id": V1lFixture.kickoffID, "tool_name": "Bash"])
    try liveHook(folder, "PreToolUse", at: 19.254, ["prompt_id": V1lFixture.kickoffID, "tool_name": "Read"])
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "PermissionRequest", at: 19.343), at: V1lFixture.live(19.343))
    guard throughTheSecondStop else { return }
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "Stop", at: 20.396), at: V1lFixture.live(20.396))
  }

  // MARK: Delta 1 — a Stop a Stop hook refused is no turn end

  /// ⟲ V1l R1 live, the whole kickoff turn: its first `Stop` (k1-ok) is never passed on — the goal's judge refused
  /// it — so the pane reads the turn as running all the way, past ten seconds after that `Stop`, through the turn's
  /// own work, the "Goal set" folded in (a prompt of the running turn, never a turn of its own), and its second
  /// `Stop`, until `turn_duration`. Then one turn end: the turn's final reply (goal-ok), a Stop hook's continuation.
  /// The transcript's turn follows it.
  func testAStopHookThatBlocksKeepsTheTurnRunning() throws {
    let folder = try folder()
    var signals = try liveUntilTheFirstStop(folder)
    var events: [PaneSignalEvent] = []
    let first = signals.draining(now: V1lFixture.live(9.8))
    (signals, events) = (first.signals, first.events)
    XCTAssertEqual(signals.machine.state, .working, "the first Stop waits for word of its turn's end")

    try append(folder, [try V1lFixture.record(run: "L1-live", note: "R1: the goal's prompt hook blocked")])
    let refused = signals.draining(now: V1lFixture.live(11.3))
    signals = refused.signals
    events += refused.events
    XCTAssertEqual(signals.machine.state, .working)
    let quiet = signals.draining(now: V1lFixture.live(14.8))
    signals = quiet.signals
    events += quiet.events
    XCTAssertEqual(signals.machine.state, .working, "the turn goes on: nothing came yet, ten seconds or not")

    try liveTheTurnGoesOn(folder)
    try append(folder, [try V1lFixture.record(run: "L1-live", note: "R1: 'Goal set' absorbed mid-turn")])
    let resumed = signals.draining(now: V1lFixture.live(20.42))
    signals = resumed.signals
    events += resumed.events
    XCTAssertFalse(Self.isAtPrompt(signals.machine.state), "\(signals.machine.state)")
    XCTAssertEqual(Self.turnEnds(events), [], "no turn end yet")
    let goalSet = events.contains { event in
      guard case .signal(let signal) = event else { return false }
      return signal.kind == .midTurnPrompt(promptID: V1lFixture.kickoffID, markers: [], isAutomatic: false)
    }
    XCTAssertTrue(goalSet, "the \"Goal set\" line came in the running turn")

    try append(
      folder,
      [
        try V1lFixture.record(run: "L1-live", note: "the continued turn's reply"),
        try V1lFixture.record(run: "L1-live", note: "system record"),
      ])
    let ended = signals.draining(now: V1lFixture.live(20.5))
    signals = ended.signals
    events += ended.events
    let ends = Self.turnEnds(events)
    XCTAssertEqual(ends.map(\.replyHead), ["goal-ok"], "one turn end: the final one")
    XCTAssertEqual(ends.map(\.isStopHookContinuation), [true])
    XCTAssertTrue(Self.isAtPrompt(signals.machine.state), "\(signals.machine.state)")
    XCTAssertEqual(signals.machine.lastTurnEnd?.replyHead, "goal-ok")
    let order = ended.events.compactMap { event -> String? in
      switch event {
      case .signal(let signal): if case .turnEnded = signal.kind { return "stop" } else { return nil }
      case .turn(let turn): return "turn:\(turn.finalText)"
      default: return nil
      }
    }
    XCTAssertEqual(order, ["stop", "turn:goal-ok"])
  }

  /// ⟲ The goal's feedback record alone holds the turn: with the turn's work not yet read (it went on 5.1 s after
  /// the `Stop`, live), the first `Stop` never passes on — not even ten seconds after it.
  func testTheFeedbackAloneHoldsTheTurnPastTheWait() throws {
    let folder = try folder()
    var signals = try liveUntilTheFirstStop(folder)
    signals = signals.draining(now: V1lFixture.live(9.8)).signals
    try append(folder, [try V1lFixture.record(run: "L1-live", note: "R1: the goal's prompt hook blocked")])
    let late = signals.draining(now: V1lFixture.live(19.8))
    signals = late.signals
    XCTAssertEqual(Self.turnEnds(late.events), [])
    XCTAssertEqual(signals.machine.state, .working)
  }

  /// ⟲ The turn's own work after its `Stop` holds it too: here the transcript is behind (its feedback record not
  /// read), and the next hook lines — a tool, the folded "Goal set", a dialog — say the turn went on. Ten seconds
  /// after the first `Stop` nothing passes on; the second `Stop`, confirmed, is the one turn end.
  func testTheTurnsOwnWorkAfterItsStopHoldsItOpen() throws {
    let folder = try folder()
    var signals = try liveUntilTheFirstStop(folder)
    let first = signals.draining(now: V1lFixture.live(9.8))
    var events = first.events
    signals = first.signals
    try liveTheTurnGoesOn(folder, throughTheSecondStop: false)
    let past = signals.draining(now: V1lFixture.live(19.8))
    signals = past.signals
    events += past.events
    XCTAssertEqual(Self.turnEnds(events), [], "the first Stop never passes on")
    try hook(folder, try V1lFixture.stdin(run: "L1-live", event: "Stop", at: 20.396), at: V1lFixture.live(20.396))
    try folder.append("transcript.jsonl", turnDurationLine(at: SignalTime.isoDate("2026-10-10T02:01:47.396Z")!))
    let ended = signals.draining(now: V1lFixture.live(20.5))
    XCTAssertEqual(Self.turnEnds(ended.events).map(\.replyHead), ["goal-ok"])
  }

  /// ⟲ Only word stamped at or after a waiting `Stop` is about it. The goal's feedback record of the FIRST `Stop`,
  /// read after the second one (the transcript behind), refused that first one: the second still passes on at its
  /// `turn_duration`.
  func testAnEarlierStopsFeedbackNeverDropsALaterStop() throws {
    let folder = try folder()
    var signals = try liveUntilTheFirstStop(folder)
    try liveTheTurnGoesOn(folder)
    signals = signals.draining(now: V1lFixture.live(20.42)).signals
    try append(
      folder,
      [
        try V1lFixture.record(run: "L1-live", note: "R1: the goal's prompt hook blocked"),
        try V1lFixture.record(run: "L1-live", note: "the continued turn's reply"),
        try V1lFixture.record(run: "L1-live", note: "system record"),
      ])
    let ended = signals.draining(now: V1lFixture.live(20.5))
    XCTAssertEqual(Self.turnEnds(ended.events).map(\.replyHead), ["goal-ok"])
    XCTAssertTrue(Self.isAtPrompt(ended.signals.machine.state))
  }

  /// ⟲ An earlier turn's `turn_duration`, read late, confirms no later `Stop`: the next turn's start ended the
  /// earlier one's wait, and the later `Stop` waits for its own word.
  func testAnEarlierTurnsDurationNeverConfirmsALaterStop() throws {
    let folder = try folder()
    var signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "SessionStart", "source": "startup"], at: Clock.at(1))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "two"], at: Clock.at(5))
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "b"], at: Clock.at(7))
    let read = signals.draining(now: Clock.at(7.05))
    signals = read.signals
    XCTAssertEqual(Self.turnEnds(read.events).map(\.replyHead), ["a"], "the next turn's start ended the first one's wait")
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(4.08)))
    let late = signals.draining(now: Clock.at(7.1))
    XCTAssertEqual(Self.turnEnds(late.events), [], "p0's turn_duration says nothing of p1's Stop")
    XCTAssertEqual(late.signals.machine.state, .working)
  }

  /// ⟲ A transcript stamp keeps whole milliseconds: a `turn_duration` cut to the `Stop` line's own millisecond
  /// reads a hair before that line's clock reading, and still confirms it.
  func testATurnDurationInTheStopsOwnMillisecondConfirmsIt() throws {
    let folder = try folder()
    let signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4.0008))
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(4)))
    let read = signals.draining(now: Clock.at(4.1))
    XCTAssertEqual(Self.turnEnds(read.events).map(\.replyHead), ["a"])
  }

  /// ⟲ The next turn's start ends a waiting `Stop`'s wait FIRST: its turn end goes out before the new prompt, and
  /// the new turn runs.
  func testTheNextTurnsStartEndsTheWaitFirst() throws {
    let folder = try folder()
    var signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    signals = signals.draining(now: Clock.at(2.1)).signals
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "two"], at: Clock.at(4.2))
    let read = signals.draining(now: Clock.at(4.3))
    let kinds = read.events.compactMap { event -> String? in
      guard case .signal(let signal) = event else { return nil }
      switch signal.kind {
      case .turnEnded: return "stop"
      case .promptSubmitted(let id, _): return "prompt \(id ?? "")"
      default: return nil
      }
    }
    XCTAssertEqual(kinds, ["stop", "prompt p1"])
    XCTAssertEqual(read.signals.machine.state, .working)
  }

  /// ⟲ Bounded: a `Stop` with no word of its turn's end passes on `confirmSeconds` after it, as it always did.
  func testAStopWithNoWordPassesOnAfterTheWait() throws {
    let folder = try folder()
    var signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4))
    let waiting = signals.draining(now: Clock.at(4 + ClaudeStopConfirmation.confirmSeconds - 0.1))
    signals = waiting.signals
    XCTAssertEqual(Self.turnEnds(waiting.events), [])
    XCTAssertEqual(signals.machine.state, .working)
    let past = signals.draining(now: Clock.at(4 + ClaudeStopConfirmation.confirmSeconds + 0.1))
    XCTAssertEqual(Self.turnEnds(past.events).map(\.replyHead), ["a"])
    XCTAssertTrue(Self.isAtPrompt(past.signals.machine.state))
  }

  /// ⟲ A transcript the hooks name but that is not there can say nothing: the `Stop` passes on in the same drain.
  func testAStopPassesOnAtOnceWithNoTranscriptToRead() throws {
    let folder = try folder()
    let signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2), transcript: "gone.jsonl")
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4), transcript: "gone.jsonl")
    let read = signals.draining(now: Clock.at(4.1))
    XCTAssertEqual(Self.turnEnds(read.events).map(\.replyHead), ["a"])
    XCTAssertTrue(Self.isAtPrompt(read.signals.machine.state))
  }

  /// ⟲ A Stop hook that refuses a `Stop` after the wait (one slower than `confirmSeconds`): that `Stop` passed on
  /// unconfirmed, and its feedback record, read later, says the turn went on — the pane holds until the next clean
  /// turn end.
  func testAStopHookThatRefusesAfterTheWaitHoldsThePane() throws {
    let folder = try folder()
    var signals = try liveUntilTheFirstStop(folder)
    signals = signals.draining(now: V1lFixture.live(9.8)).signals
    let lapsed = signals.draining(now: V1lFixture.live(9.718 + ClaudeStopConfirmation.confirmSeconds + 0.1))
    signals = lapsed.signals
    XCTAssertEqual(Self.turnEnds(lapsed.events).map(\.replyHead), ["k1-ok"])
    var feedback = try V1lFixture.record(run: "L1-live", note: "R1: the goal's prompt hook blocked")
    feedback["timestamp"] = transcriptStamp(V1lFixture.live(21))
    try append(folder, [feedback])
    signals = signals.draining(now: V1lFixture.live(21.1)).signals
    XCTAssertEqual(signals.machine.state, .unknown(AgentPaneSignals.stopWentOnReason))
  }

  /// ⟲ The owner's Enter typed while a `Stop` waits (Claude still runs its Stop hooks), which sent nothing, gets its
  /// match window from the turn's confirmed end: it lapses into an unseen Enter, as one typed during the turn does.
  func testAnEnterTypedWhileAStopWaitsLapsesAfterItsTurnEnds() throws {
    let folder = try folder()
    var signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4))
    signals = signals.draining(now: Clock.at(4.02)).signals
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(4.05))
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(4.08)))
    signals = signals.draining(now: Clock.at(4.3)).signals
    XCTAssertEqual(signals.machine.lastTurnEnd?.replyHead, "a")
    XCTAssertEqual(signals.machine.unsentInput(now: Clock.at(7)), .unseenEnter)
  }

  /// ⟲ `stop_hook_active` is read: the live second `Stop` of the refused turn says a Stop hook kept it going; the
  /// first says nothing of the kind.
  func testStopHookActiveIsRead() throws {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: .claudePersonal)
    for (t, isContinuation) in [(9.718, false), (20.396, true)] {
      let stdin = try JSONSerialization.data(withJSONObject: try V1lFixture.stdin(run: "L1-live", event: "Stop", at: t))
      let line = ClaudeHookProjection.line(stdin: stdin, event: "Stop", agent: testAgent, generation: 1, at: V1lFixture.live(t))
      guard case .hook(let hook) = reader.read(line: line.dropLast(), now: V1lFixture.live(t)), case .stop(let end) = hook.kind
      else { return XCTFail("\(t)") }
      XCTAssertEqual(end.isStopHookContinuation, isContinuation, "\(t)")
      XCTAssertEqual(end.promptID, V1lFixture.kickoffID)
    }
  }

  /// ⟲ The feedback record reads as what it is: a Stop hook refused the turn's `Stop`, with the turn's prompt id
  /// and its own time. The goal's kickoff text, `isMeta` too, stays no prompt.
  func testTheFeedbackRecordIsRead() throws {
    let feedback = try V1lFixture.record(run: "L1-live", note: "R1: the goal's prompt hook blocked")
    XCTAssertEqual(
      try V1lFixture.parse(feedback),
      .stopHookFeedback(promptID: V1lFixture.kickoffID, at: SignalTime.isoDate("2026-10-10T02:01:38.179Z")))
    let kickoff = try V1lFixture.record(run: "L1-live", note: "R1: the goal kickoff text")
    XCTAssertEqual(try V1lFixture.parse(kickoff), .other(type: "user/meta"))
  }

  // MARK: Item 5 — bash mode (a check)

  /// ⟲ V1l side (z2): a bash-mode `!cmd` fires no `UserPromptSubmit` and no tool hooks; Claude then answers its
  /// output in a turn with a `Stop` and no `UserPromptSubmit` (`respondToBashCommands`; OWED live). The pane reads
  /// that turn's start nowhere — but the owner's own `!cmd` Enter, taken by no prompt, holds every write as unseen
  /// throughout and after it. Nothing fails open.
  func testABashModeTurnLeavesThePaneHeldByItsEnter() throws {
    let folder = try folder()
    var signals = pane(folder, launchedAt: Clock.at(0))
    try hook(folder, ["hook_event_name": "UserPromptSubmit", "prompt_id": "p0", "prompt": "one"], at: Clock.at(2))
    try append(folder, [Self.typedRecord("p0", "one", at: Clock.at(1.99))])
    try hook(folder, ["hook_event_name": "Stop", "prompt_id": "p0", "last_assistant_message": "a"], at: Clock.at(4))
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(4.08)))
    signals = signals.draining(now: Clock.at(4.2)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(20))
    signals = signals.drainingSpool(now: Clock.at(21)).signals
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(21))
    let bash = try V1lFixture.records(run: "z2-isolated").filter { ($0["promptId"] as? String) == "00000000-0000-4000-8000-000000000204" }
    try append(folder, bash.map { record in
      var record = record
      record["timestamp"] = transcriptStamp(Clock.at(record["turnOrigin"] == nil ? 21.1 : 25.6))
      return record
    })
    let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker())
    for now in [21.5, 24, 26] {
      signals = signals.draining(now: Clock.at(now)).signals
      let verdict = signals.machine.injectionVerdict(for: .message, now: Clock.at(now), context: context)
      XCTAssertTrue(verdict.holds.contains(.unseenEnter) || verdict.holds.contains(.userTyping), "\(now) \(verdict.holds)")
    }
    try hook(
      folder, ["hook_event_name": "Stop", "prompt_id": "00000000-0000-4000-8000-000000000204", "last_assistant_message": "b"],
      at: Clock.at(30))
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(30.08)))
    signals = signals.draining(now: Clock.at(30.2)).signals
    XCTAssertTrue(Self.isAtPrompt(signals.machine.state) || signals.machine.hasUnsentDraft)
    let verdict = signals.machine.injectionVerdict(for: .message, now: Clock.at(31), context: context)
    XCTAssertTrue(verdict.holds.contains(.unseenEnter), "\(verdict.holds)")
  }
}
