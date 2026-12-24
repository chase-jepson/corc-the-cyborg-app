import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// cl5a, review-cl5d M3 and S5 — a teammate's report reaches an idle lead as a turn Claude starts with no hook at all
/// (V1o F6, Claude 2.1.302): 0.12–0.31 s after the teammate's `TeammateIdle`, ~0.8 s after an interrupted
/// teammate's lone `SubagentStop`, 0.36–0.41 s after its `SendMessage` to `team-lead`. From that line every write
/// holds (`teammateReportDue`) until the turn has shown — its transcript record, the idle notice or the message, with
/// the running prompt's id (V1n delta 5) — and its `Stop` has passed on; or, with no record, until a bound passes.
/// Real spool and transcript files, read by the pane's own tailers; every time is a fixed stamp.
final class ClaudeTeammateReportTests: XCTestCase {
  private static let mate = "av1o-mate-FAKE000000000001"
  private static let running = "p2"
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: Support

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
  }

  private func pane(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.302", expectsStatusLine: false))
  }

  private func hook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func agentHook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    try hook(folder, event, at: seconds, fields.merging(["agent_id": Self.mate, "agent_type": "v1o-mate", "prompt_id": Self.running]) { old, _ in old })
  }

  /// A transcript user record of V1o's `kind` (the first of it), restamped at `seconds` under prompt id `promptID`:
  /// every key it had that says who sent it, and its text.
  private func record(_ kind: String, at seconds: TimeInterval, promptID: String = ClaudeTeammateReportTests.running) throws -> String {
    let rows = try Fixture.lines("claude/v1o-transcript-records.jsonl").compactMap {
      try JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    let row = try XCTUnwrap(rows.first { $0["kind"] as? String == kind }, kind)
    let keys = try XCTUnwrap(row["keys"] as? [String])
    var record: [String: Any] = [
      "type": "user", "isSidechain": false, "promptId": promptID, "timestamp": transcriptStamp(Clock.at(seconds)),
      "message": ["role": "user", "content": try XCTUnwrap(row["text"] as? String)],
    ]
    for key in ["turnOrigin", "origin", "isMeta", "promptSource"] where keys.contains(key) { record[key] = row[key] }
    return String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self) + "\n"
  }

  private func stop(_ folder: TempFolder, at seconds: TimeInterval, reply: String = "ok") throws {
    try hook(
      folder, "Stop", at: seconds,
      ["prompt_id": Self.running, "last_assistant_message": reply,
       "background_tasks": [["id": "tFAKE0001", "type": "teammate", "status": "running", "description": "v1o mate"]]])
  }

  /// An idle lead: started, its prompt `p2` at 1 s, its `Stop` at 5 s confirmed by `turn_duration`, a teammate listed.
  private func idleLead(_ folder: TempFolder) throws -> AgentPaneSignals {
    try hook(folder, "SessionStart", at: 0, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 1, ["prompt_id": Self.running, "prompt": "spawn a teammate"])
    try stop(folder, at: 5)
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(5.08)))
    let idle = pane(folder).draining(now: Clock.at(6)).signals
    XCTAssertEqual(idle.machine.state, .atPrompt(since: Clock.at(5)))
    XCTAssertEqual(holds(idle, now: 30), [], "the idle lead takes a write")
    return idle
  }

  private func holds(_ signals: AgentPaneSignals, _ kind: WriteKind = .message, now seconds: TimeInterval,
                     checkpoint: VerdictCheckpoint = .beforePaste) -> [InjectionHold] {
    signals.machine.injectionVerdict(
      for: kind, checkpoint: checkpoint, now: Clock.at(seconds), context: openContext(terminal: .readyForPaste(lastOutput: 0)))
      .holds
  }

  private func assertEveryWriteHolds(
    _ signals: AgentPaneSignals, now seconds: TimeInterval, with hold: InjectionHold = .teammateReportDue,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        XCTAssertTrue(
          holds(signals, kind, now: seconds, checkpoint: checkpoint).contains(hold), "\(kind) at \(checkpoint)",
          file: file, line: line)
      }
    }
  }

  // MARK: The idle notice (V1o A120's timeline)

  /// ⟲ V1o A120: the teammate's `SubagentStop` (49.212) and `TeammateIdle` (49.262), the idle notice's record
  /// (49.678), its `Stop` (51.584) and `turn_duration`. From the first line every write holds — the handoff request,
  /// Deliver Now and Continue too, at every checkpoint — while the lead still reads at its prompt; the record opens
  /// the notice turn; its confirmed `Stop` ends both.
  func testATeammatesIdleHoldsEveryWriteUntilItsNoticeTurnEnds() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    try agentHook(folder, "SubagentStop", at: 49.212, ["last_assistant_message": "finished"])
    signals = signals.draining(now: Clock.at(49.22)).signals
    XCTAssertEqual(signals.machine.state, .atPrompt(since: Clock.at(5)), "a teammate's line moves no phase")
    assertEveryWriteHolds(signals, now: 49.22)
    XCTAssertEqual(holds(signals, now: 49.22), [.teammateReportDue])

    try agentHook(folder, "TeammateIdle", at: 49.262, ["teammate_name": "v1o-mate", "team_name": "<team>"])
    signals = signals.draining(now: Clock.at(49.3)).signals
    assertEveryWriteHolds(signals, now: 49.3)

    try folder.append("transcript.jsonl", try record("idle-notice", at: 49.678))
    signals = signals.draining(now: Clock.at(49.7)).signals
    XCTAssertEqual(signals.machine.state, .working, "the notice turn runs")
    XCTAssertTrue(signals.machine.isTurnOpen)
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(49.7)), .turnRunning, "the session's own turn, no background task's")
    assertEveryWriteHolds(signals, now: 49.7)

    try stop(folder, at: 51.584, reply: "notice-ok")
    signals = signals.draining(now: Clock.at(51.6)).signals
    XCTAssertEqual(signals.machine.state, .working, "its Stop waits for word of the turn's end")
    assertEveryWriteHolds(signals, now: 51.6)
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(51.66)))
    signals = signals.draining(now: Clock.at(51.7)).signals
    guard case .atPrompt(let since) = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
    XCTAssertEqual(since.timeIntervalSince(Clock.at(51.584)), 0, accuracy: 0.001)
    XCTAssertEqual(holds(signals, now: 53), [], "the report came and its turn ended")
  }

  /// ⟲ V1o C120: an interrupted teammate sends a `SubagentStop` and NO `TeammateIdle`, and the idle-notice turn still
  /// runs. That line alone holds until the notice turn ends.
  func testAnInterruptedTeammatesStopAloneHoldsUntilItsNoticeTurnEnds() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    try agentHook(folder, "SubagentStop", at: 10.677)
    signals = signals.draining(now: Clock.at(10.7)).signals
    assertEveryWriteHolds(signals, now: 10.7)
    try folder.append("transcript.jsonl", try record("idle-notice", at: 11.606))
    try stop(folder, at: 12.497)
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(12.58)))
    signals = signals.draining(now: Clock.at(12.6)).signals
    XCTAssertEqual(holds(signals, now: 14), [])
  }

  /// ⟲ V1o A80, smoke2: a teammate's `SendMessage` to `team-lead` starts a lead turn with NO main-chain line at all;
  /// only the teammate's own `PostToolUse` comes first. It holds until that message turn ends.
  func testATeammatesMessageToTheLeadHoldsUntilItsTurnEnds() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    try agentHook(
      folder, "PostToolUse", at: 41.160,
      ["tool_name": "SendMessage", "tool_input": ["to": "team-lead", "summary": "mate done", "message": "mate-done"]])
    signals = signals.draining(now: Clock.at(41.2)).signals
    XCTAssertEqual(signals.machine.state, .atPrompt(since: Clock.at(5)))
    assertEveryWriteHolds(signals, now: 41.2)
    try folder.append("transcript.jsonl", try record("teammate-message", at: 41.623))
    signals = signals.draining(now: Clock.at(41.7)).signals
    XCTAssertEqual(signals.machine.state, .working, "the message turn runs")
    try stop(folder, at: 43.55)
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(43.63)))
    signals = signals.draining(now: Clock.at(43.7)).signals
    XCTAssertEqual(holds(signals, now: 45), [])
  }

  /// ⟲ review-cl5d SHOULD-3b: every recipient reaches the lead — `team-lead` and its team address, `main`, everyone,
  /// one CommandOS can't read, and a lead a custom team config named otherwise (`lead`) — but a name this session's
  /// agents go by (their lines' `agent_type`): a message to another teammate starts no lead turn, so it holds
  /// nothing. A teammate whose own line did not come yet is unknown: a message to it holds (fail closed).
  func testEveryMessageHoldsButOneToAKnownAgent() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let message = { (recipient: String?) in
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .messageSent(to: recipient), agentType: "v1o-mate")), at: 9)
    }
    for recipient in ["team-lead", "team-lead@<team>", "main", "*", "lead", "v1o-other", nil] as [String?] {
      let after = idle.applying(message(recipient))
      XCTAssertEqual(after.injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).holds, [.teammateReportDue], "\(recipient ?? "none")")
    }
    let seen = idle.applying(
      signal(.subAgent(SubAgentSignal(agentID: "av1o-other-FAKE", event: .toolStarted(name: "Bash"), agentType: "v1o-other")), at: 8))
    XCTAssertEqual(
      seen.applying(message("v1o-other")).injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).holds, [],
      "a message to a teammate this session showed")
    XCTAssertEqual(
      seen.applying(message("lead")).injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).holds,
      [.teammateReportDue], "a lead named otherwise")
    XCTAssertEqual(
      seen.applying(message("main")).injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).holds,
      [.teammateReportDue], "the fixed list always reaches the lead")
  }

  // MARK: The bound (review-cl5d S5)

  /// ⟲ No record of the turn ever comes (V1n saw one notice turn of one): the hold ends `reportWaitSeconds` after
  /// the line — never before, never while the output still prints, never while the transcript is behind — and never
  /// stays for good.
  func testWithNoRecordTheHoldEndsAtItsBound() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let due = idle.applying(signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20))
    let wait = AgentInputStateMachine.reportWaitSeconds
    let early = due.endingReportWait(now: Clock.at(20 + wait - 0.1), isTranscriptCaughtUp: true)
    XCTAssertEqual(early.injectionVerdict(for: .message, now: Clock.at(36), context: openContext()).holds, [.teammateReportDue])
    let behind = due.endingReportWait(now: Clock.at(20 + wait), isTranscriptCaughtUp: false)
    XCTAssertEqual(behind.injectionVerdict(for: .message, now: Clock.at(36), context: openContext()).holds, [.teammateReportDue])
    let ended = due.endingReportWait(now: Clock.at(20 + wait), isTranscriptCaughtUp: true)
    XCTAssertEqual(ended.injectionVerdict(for: .message, now: Clock.at(36), context: openContext()).holds, [])
  }

  /// ⟲ review-cl5d SHOULD-3a: the bound is the transcript's alone — it ends while the output still prints — and the
  /// screen keeps its own guard: rule 4's `recentOutput` still holds the write until the output is quiet. So the
  /// bound loosens nothing, and a lane that changes rule 4 changes it in one place.
  func testTheBoundIsTheTranscriptsAloneAndRule4StillGuardsTheScreen() throws {
    let due = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20))
    let ended = due.endingReportWait(now: Clock.at(35), isTranscriptCaughtUp: true)
    let printing = TerminalModeTracker.readyForPaste(lastOutput: 34.8)
    XCTAssertEqual(
      ended.injectionVerdict(for: .message, now: Clock.at(35), context: openContext(terminal: printing)).holds, [.recentOutput])
    XCTAssertEqual(
      ended.injectionVerdict(for: .message, now: Clock.at(36), context: openContext(terminal: printing)).holds, [])
  }

  /// ⟲ The same through the pane's drains, with no transcript record: still held 14.9 s after the line, released once
  /// 15 s have passed — and an hour on, nothing holds.
  func testThePanesDrainsEndTheHoldAtItsBound() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    try agentHook(folder, "TeammateIdle", at: 20)
    signals = signals.draining(now: Clock.at(20.1)).signals
    signals = signals.draining(now: Clock.at(34.9)).signals
    XCTAssertEqual(holds(signals, now: 34.9), [.teammateReportDue])
    signals = signals.draining(now: Clock.at(35.1)).signals
    XCTAssertEqual(holds(signals, now: 35.1), [])
    XCTAssertEqual(holds(signals.draining(now: Clock.at(3_600)).signals, now: 3_600), [])
  }

  /// ⟲ review-cl5d SHOULD-3a through the pane's own drains: the output still prints at the bound (a teammate's ticker,
  /// say), and the hold ends all the same — what holds the write then is rule 4's own `recentOutput`, for the screen.
  func testThePanesBoundEndsWhileTheOutputPrintsAndRule4HoldsTheScreen() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    signals = signals.feedingOutput(Data("\u{1B}[?2004h❯ ".utf8), at: Clock.at(6))
    try agentHook(folder, "TeammateIdle", at: 20)
    signals = signals.draining(now: Clock.at(20.1)).signals
    signals = signals.feedingOutput(Data("12s · ↓ 67.6k tokens".utf8), at: Clock.at(34.95))
    signals = signals.draining(now: Clock.at(35.1)).signals
    let context = openContext(terminal: signals.terminal)
    XCTAssertEqual(signals.machine.injectionVerdict(for: .message, now: Clock.at(35.1), context: context).holds, [.recentOutput])
  }

  /// ⟲ A line that comes while the lead's own turn runs — an agent it ran stops — waits for the bound from the lead's
  /// newest line: the lead's `Stop` restarts it, so the moment right after that turn end, when a notice turn would
  /// start, still holds.
  func testTheBoundRunsFromTheLeadsNewestLine() throws {
    let working = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.promptSubmitted(promptID: "p3", markers: []), at: 10), signal(.toolStarted(name: "Agent"), at: 11),
      signal(.subAgent(SubAgentSignal(agentID: "a1", event: .stopped)), at: 12),
      signal(.toolFinished(name: "Agent"), at: 13), signal(.turnEnded(TurnEnd(promptID: "p3", replyHead: "ok")), at: 18),
    ])
    let soon = working.endingReportWait(now: Clock.at(27.5), isTranscriptCaughtUp: true)
    XCTAssertEqual(soon.injectionVerdict(for: .message, now: Clock.at(28), context: openContext()).holds, [.teammateReportDue])
    let later = working.endingReportWait(now: Clock.at(33), isTranscriptCaughtUp: true)
    XCTAssertEqual(later.injectionVerdict(for: .message, now: Clock.at(33), context: openContext()).holds, [])
  }

  /// ⟲ A record read, and its turn never ends cleanly: it fails at once (a full lead). The failure ends the report
  /// too: what holds then is the failure's own hold.
  func testAFailedReportTurnEndsTheReport() throws {
    let due = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20),
      signal(.teammateTurnRecorded(promptID: "p1"), at: 20.4),
    ])
    let failed = due.applying(signal(.turnFailed(TurnFailure(error: "overloaded", kind: .other)), at: 21))
    XCTAssertEqual(failed.injectionVerdict(for: .message, now: Clock.at(40), context: openContext()).holds, [.turnFailed(error: "overloaded")])
  }

  // MARK: Order

  /// ⟲ The lead's `Stop` still waits for word of its turn's end (10 s, no `turn_duration` while a teammate lives)
  /// when the idle notice's record comes, with the same running prompt id: that turn goes on into the notice turn. The
  /// first `Stop` is never applied; the notice turn's own `Stop` ends it.
  func testAWaitingStopGoesOnIntoTheNoticeTurn() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 0, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 1, ["prompt_id": Self.running, "prompt": "spawn a teammate"])
    try stop(folder, at: 5, reply: "lead-ok")
    var signals = pane(folder).draining(now: Clock.at(5.1)).signals
    XCTAssertEqual(signals.machine.state, .working, "the lead's Stop waits")
    try agentHook(folder, "TeammateIdle", at: 7)
    try folder.append("transcript.jsonl", try record("idle-notice", at: 7.4))
    signals = signals.draining(now: Clock.at(7.5)).signals
    XCTAssertEqual(signals.machine.state, .working)
    signals = signals.draining(now: Clock.at(16)).signals
    XCTAssertEqual(signals.machine.state, .working, "past the first Stop's 10 s: it went on, it never lapses")
    XCTAssertNil(signals.machine.lastCleanTurnEndAt)
    try stop(folder, at: 17, reply: "notice-ok")
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(17.08)))
    signals = signals.draining(now: Clock.at(17.1)).signals
    XCTAssertEqual(signals.machine.state, .atPrompt(since: Clock.at(17)))
    XCTAssertEqual(signals.machine.lastTurnEnd?.replyHead, "notice-ok")
    XCTAssertEqual(holds(signals, now: 19), [])
  }

  /// ⟲ Read late: the notice turn's `Stop` applied before its record (a transcript read behind). The record opens
  /// nothing — that turn is over — and the report it answers is over too; nothing holds for good.
  func testARecordReadAfterItsTurnsEndEndsTheReportAndOpensNothing() throws {
    let ended = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20),
      signal(.turnEnded(TurnEnd(promptID: "p1", replyHead: "notice-ok")), at: 22),
    ])
    XCTAssertEqual(ended.injectionVerdict(for: .message, now: Clock.at(23), context: openContext()).holds, [.teammateReportDue])
    let read = ended.applying(signal(.teammateTurnRecorded(promptID: "p1"), at: 20.4))
    XCTAssertEqual(read.state, .atPrompt(since: Clock.at(22)))
    XCTAssertEqual(read.injectionVerdict(for: .message, now: Clock.at(23), context: openContext()).holds, [])
  }

  /// ⟲ Read late the other way: the record and its turn's end came first, then the line that said a report was due
  /// (the spool read behind). That report came and went: nothing is held.
  func testALineReadAfterItsReportsTurnEndedHoldsNothing() throws {
    let ended = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.teammateTurnRecorded(promptID: "p1"), at: 20.4),
      signal(.turnEnded(TurnEnd(promptID: "p1", replyHead: "notice-ok")), at: 22),
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20),
    ])
    XCTAssertEqual(ended.injectionVerdict(for: .message, now: Clock.at(23), context: openContext()).holds, [])
  }

  /// ⟲ A second teammate's line after the first one's record: the report due now is the second one's, and the first
  /// one's turn end does not end it.
  func testANewerLineWaitsForItsOwnReport() throws {
    let second = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20),
      signal(.teammateTurnRecorded(promptID: "p1"), at: 20.4),
      signal(.subAgent(SubAgentSignal(agentID: "av1o-other", event: .wentIdle)), at: 21),
      signal(.turnEnded(TurnEnd(promptID: "p1", replyHead: "notice-ok")), at: 22),
    ])
    XCTAssertEqual(second.injectionVerdict(for: .message, now: Clock.at(23), context: openContext()).holds, [.teammateReportDue])
  }

  /// ⟲ review-cl5d LOW-2: two lines (A at 20, B at 21), and A's record (20.4) read only after B — then A's turn ends
  /// at 22. That turn answered A, not B: B is still due. An older record never answers a newer line.
  func testAnOlderRecordReadLateNeverAnswersANewerLine() throws {
    let due = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .wentIdle)), at: 20),
      signal(.subAgent(SubAgentSignal(agentID: "av1o-other", event: .wentIdle)), at: 21),
      signal(.teammateTurnRecorded(promptID: "p1"), at: 20.4),
      signal(.turnEnded(TurnEnd(promptID: "p1", replyHead: "notice-ok")), at: 22),
    ])
    XCTAssertEqual(due.injectionVerdict(for: .message, now: Clock.at(23), context: openContext()).holds, [.teammateReportDue])
  }

  /// ⟲ review-cl5d SHOULD-1: a sub-agent's hand-back is a `UserPromptSubmit` and a turn of its own, begun after the
  /// line: that turn's end frees writes at once. A turn begun before the line (the lead's own) does not.
  func testAHandBacksOwnTurnEndsTheReportAtItsEnd() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let stopped = signal(.subAgent(SubAgentSignal(agentID: "aFAKE", event: .stopped, agentType: "general-purpose")), at: 20)
    let handBack = idle.applying([
      stopped, signal(.promptSubmitted(promptID: "p2", markers: []), at: 20.3),
      signal(.turnEnded(TurnEnd(promptID: "p2", replyHead: "noted")), at: 25),
    ])
    XCTAssertEqual(handBack.injectionVerdict(for: .deliverNow, now: Clock.at(25.1), context: openContext()).holds, [])
    let ownTurn = idle.applying([
      signal(.promptSubmitted(promptID: "p2", markers: []), at: 15), stopped,
      signal(.turnEnded(TurnEnd(promptID: "p2", replyHead: "ran it")), at: 25),
    ])
    XCTAssertEqual(
      ownTurn.injectionVerdict(for: .deliverNow, now: Clock.at(25.1), context: openContext()).holds, [.teammateReportDue])
  }

  /// ⟲ A fresh session start and the session's end leave nothing due.
  func testAFreshStartOrTheEndLeavesNothingDue() throws {
    let due = AgentInputStateMachine.claudeAtPrompt().applying(signal(.subAgent(SubAgentSignal(agentID: Self.mate, event: .stopped)), at: 20))
    for end in [AgentSignal.Kind.sessionEnded(reason: "prompt_input_exit"), .sessionStarted(.startup)] {
      let after = due.applying(signal(end, at: 21))
      XCTAssertFalse(after.injectionVerdict(for: .message, now: Clock.at(22), context: openContext()).holds.contains(.teammateReportDue), "\(end)")
    }
  }

  // MARK: The record (V1n delta 5)

  /// ⟲ V1o's idle notice and its `team-lead` message records read as a teammate's message — a signal of their own
  /// with the running prompt's id, never a prompt (no record watch takes their markers). A person's prompt with the
  /// same text says who sent it, and stays a prompt; the peer `<agent-message>` record stays a turn Claude started.
  func testTheTeammateRecordsAndTheirLookAlikes() throws {
    for kind in ["idle-notice", "teammate-message"] {
      let parsed = ClaudeTranscriptParser.parse(line: Data(try record(kind, at: 3).utf8))
      guard case .teammateMessage(let prompt) = parsed else { return XCTFail("\(kind): \(parsed)") }
      XCTAssertEqual(prompt.promptID, Self.running)
      XCTAssertEqual(
        parsed.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(9)),
        signal(.teammateTurnRecorded(promptID: Self.running), at: 3), kind)
    }
    let notice = try record("idle-notice", at: 3)
    let text = try XCTUnwrap(
      (try JSONSerialization.jsonObject(with: Data(notice.utf8)) as? [String: Any]).flatMap { ($0["message"] as? [String: Any])?["content"] as? String })
    let typed: [String: Any] = [
      "type": "user", "promptId": "p9", "timestamp": transcriptStamp(Clock.at(3)), "message": ["role": "user", "content": text],
      "origin": ["kind": "human"], "promptSource": "typed", "turnOrigin": "human",
    ]
    let owner = ClaudeTranscriptParser.parse(line: try JSONSerialization.data(withJSONObject: typed))
    guard case .userPrompt(let prompt) = owner else { return XCTFail("\(owner)") }
    XCTAssertTrue(prompt.isPersonTyped)
    for key in ["origin", "promptSource", "turnOrigin"] {
      var partial = typed
      partial[key] = nil
      partial["turnOrigin"] = key == "turnOrigin" ? nil : "human"
      guard case .userPrompt = ClaudeTranscriptParser.parse(line: try JSONSerialization.data(withJSONObject: partial)) else {
        return XCTFail("a record that names \(partial.keys.sorted()) is no teammate's")
      }
    }
    let peer = ClaudeTranscriptParser.parse(line: Data(try record("agent-message", at: 3).utf8))
    XCTAssertEqual(
      peer.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(9)),
      signal(.automaticPromptRecorded(promptID: Self.running), at: 3))
  }

  /// ⟲ The transcript's turns go on as before: the record opens a turn of its own, with its text as the prompt.
  func testTheRecordStartsATranscriptTurnAsAPromptDid() throws {
    let parsed = ClaudeTranscriptParser.parse(line: Data(try record("idle-notice", at: 3).utf8))
    let step = ClaudeTurnAssembler().adding(parsed).assembler.adding(.turnDuration(at: Clock.at(4)))
    XCTAssertEqual(step.turn?.promptID, Self.running)
    XCTAssertTrue(step.turn?.prompt?.text.hasPrefix(ClaudeTranscriptParser.teammateMessageStart) ?? false)
  }

  // MARK: The rotation's look

  /// ⟲ After the handoff turn's confirmed end, a teammate's notice turn: the rotation's last look reads it as the
  /// session's own work since the handoff (`activitySinceHandoff`: "This session kept working after its handoff."), as
  /// it did when this record read as a prompt — never as a background task's turn.
  func testTheNoticeTurnAfterTheHandoffIsActivitySinceIt() throws {
    let folder = try folder()
    var signals = try idleLead(folder)
    XCTAssertEqual(signals.turnSettle(now: Clock.at(6), since: .built(at: Clock.at(5.5))), .settled)
    try agentHook(folder, "TeammateIdle", at: 7)
    try folder.append("transcript.jsonl", try record("idle-notice", at: 7.4))
    signals = signals.draining(now: Clock.at(7.5)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(7.5)), .turnRunning)
    XCTAssertEqual(signals.turnSettle(now: Clock.at(7.5), since: .built(at: Clock.at(5.5))), .activitySinceHandoff)
  }
}
