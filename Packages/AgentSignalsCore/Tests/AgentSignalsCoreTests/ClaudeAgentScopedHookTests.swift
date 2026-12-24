import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-install MUST-1 — Claude 2.1.296 fires the SESSION's hooks for what happens inside a sub-agent or an
/// in-process teammate, with the main session's id, transcript path and prompt id, marked only by a top-level
/// `agent_id` (V1m line 19; the binary's hook inputs). Such a line is never the pane's own turn: it starts, ends
/// and fails nothing in the pane, and never says the pane's context is full or its account at a limit. One case is
/// the pane's own: the failure of a compaction's own request, which ends that compaction.
final class ClaudeAgentScopedHookTests: XCTestCase {
  private static let subAgent = "fake-sub-agent-0001"
  private static let teammate = "fake-teammate-0002"
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: Support

  private func spoolLine(_ event: String, _ fields: [String: Any] = [:], at seconds: TimeInterval = 1) throws -> Data {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = stdin["session_id"] ?? "s1"
    return ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Clock.at(seconds))
  }

  private func hook(_ event: String, _ fields: [String: Any] = [:], at seconds: TimeInterval = 1) throws -> ClaudeHookEvent {
    let line = try spoolLine(event, fields, at: seconds)
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(seconds)) else {
      XCTFail("not a hook line: \(String(decoding: line, as: UTF8.self))")
      throw Fixture.FixtureError.missing(event)
    }
    return hook
  }

  /// A sub-agent's "Prompt is too long", in the key shape of V1m line 19.
  private func overflow(agent: String? = ClaudeAgentScopedHookTests.subAgent) -> [String: Any] {
    var fields: [String: Any] = [
      "cwd": "/private/tmp", "effort": ["level": "medium"], "error": "invalid_request",
      "last_assistant_message": "Prompt is too long", "prompt_id": "p1",
      "error_details": "prompt is too long: 210000 tokens > 200000 maximum",
    ]
    fields["agent_id"] = agent
    return fields
  }

  private var overflowFailure: TurnFailure {
    TurnFailure(
      error: "invalid_request",
      kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: 210_000, limitTokens: 200_000)))
  }

  private func subAgentSignal(_ event: SubAgentSignal.Event, agent: String = ClaudeAgentScopedHookTests.subAgent) -> AgentSignal.Kind {
    .subAgent(SubAgentSignal(agentID: agent, event: event))
  }

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    return folder
  }

  private func pane(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.296", expectsStatusLine: false))
  }

  private func append(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    try folder.append("signals.jsonl", String(decoding: try spoolLine(event, fields, at: seconds), as: UTF8.self))
  }

  private func holds(_ machine: AgentInputStateMachine, now seconds: TimeInterval) -> [InjectionHold] {
    machine.injectionVerdict(for: .message, now: Clock.at(seconds), context: openContext()).holds
  }

  /// A Claude pane in its own turn: a prompt, then a tool call.
  private func working() -> AgentInputStateMachine {
    AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 6), signal(.toolStarted(name: "Agent"), at: 7)])
  }

  // MARK: A — the agent id is read

  /// ⟲ The helper keeps `agent_id` in the spool line, and the app reads it back.
  func testTheSpoolLineKeepsTheAgentID() throws {
    let line = try spoolLine("PreToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent, "agent_type": "lane-x"])
    XCTAssertTrue(String(decoding: line, as: UTF8.self).contains("\"agent_id\":\"\(Self.subAgent)\""))
    let hook = try hook(
      "PreToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent, "transcript_path": "/private/tmp/t.jsonl", "tool_use_id": "toolu_FAKE00000000000000000009"])
    XCTAssertEqual(hook.agentID, Self.subAgent)
    XCTAssertEqual(hook.kind, .preToolUse(tool: "Bash"))
    XCTAssertEqual(hook.missingFields, [])
  }

  /// ⟲ No key, null and "" are the pane's own main chain.
  func testNoKeyNullAndEmptyAgentIDAreTheMainChain() throws {
    for agent: Any? in [nil, NSNull(), ""] {
      var fields: [String: Any] = ["tool_name": "Bash"]
      if let agent { fields["agent_id"] = agent }
      let hook = try hook("PreToolUse", fields)
      XCTAssertNil(hook.agentID, "\(String(describing: agent))")
      XCTAssertEqual(hook.signal.kind, .toolStarted(name: "Bash"), "\(String(describing: agent))")
      XCTAssertFalse(String(decoding: try spoolLine("PreToolUse", fields), as: UTF8.self).contains("agent_id"))
    }
  }

  /// ⟲ A spool line written before the helper kept `agent_id` still reads, as the main chain: a main turn's
  /// "Prompt is too long" is the pane's full context, as before.
  func testAnOldSpoolLineWithNoAgentIDKeyIsTheMainChain() throws {
    let at = Clock.at(1).timeIntervalSince1970
    let old = #"{"agent":"\#(testAgent)","at":\#(at),"error":"invalid_request","event":"StopFailure","gen":1,"limit_tokens":200000,"prompt_id":"p1","reply_head":"Prompt is too long","reply_length":18,"request_tokens":210000,"session_id":"s1","src":"hook","v":1}"#
    guard case .hook(let hook) = reader.read(line: Data(old.utf8), now: Clock.at(1)) else { return XCTFail("not a hook line") }
    XCTAssertNil(hook.agentID)
    XCTAssertEqual(hook.signal.kind, .turnFailed(overflowFailure))
  }

  /// ⟲ An `agent_id` that is no string can't say whose event the line is: unreadable, at the helper and at the
  /// reader — a hold until the next clean turn end, never a turn end or a failure of the pane.
  func testAnAgentIDThatIsNoStringIsUnreadable() throws {
    for odd: Any in [7, ["id": "x"], [Self.subAgent], true] {
      let hook = try hook("StopFailure", overflow().merging(["agent_id": odd]) { $1 })
      XCTAssertEqual(hook.kind, .unreadable, "\(odd)")
      guard case .unrecognized = hook.signal.kind else { return XCTFail("\(odd): \(hook.signal.kind)") }
    }
    let at = Clock.at(1).timeIntervalSince1970
    let forged = #"{"agent":"\#(testAgent)","agent_id":7,"at":\#(at),"error":"invalid_request","event":"StopFailure","gen":1,"reply_head":"Prompt is too long","session_id":"s1","src":"hook","v":1}"#
    guard case .hook(let hook) = reader.read(line: Data(forged.utf8), now: Clock.at(1)) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.kind, .unreadable)
    guard case .unrecognized = hook.signal.kind else { return XCTFail("\(hook.signal.kind)") }
  }

  /// ⟲ The agent id stays through every trim of a line that is too long, down to the bare line: without it, a
  /// sub-agent's failure would read as the pane's own. And the widest bare line — every text at its cut, every
  /// byte 6 once escaped — still fits under the cap with its agent id.
  func testTheAgentIDSurvivesEveryTrim() throws {
    let wide = String(repeating: "\u{1}", count: 300)  // 6 bytes each once escaped
    var fields = overflow()
    for key in ["session_id", "prompt_id", "tool_name", "error", "reason", "trigger", "source", "notification_type"] {
      fields[key] = wide
    }
    let line = try spoolLine("StopFailure", fields)
    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    guard case .hook(let trimmed) = reader.read(line: line, now: Clock.at(1)) else { return XCTFail("not a hook line") }
    XCTAssertEqual(trimmed.agentID, Self.subAgent)
    guard case .subAgent = trimmed.signal.kind else { return XCTFail("\(trimmed.signal.kind)") }

    fields["agent_id"] = wide
    let widest = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: fields.merging(["hook_event_name": wide]) { $1 }), event: wide,
      agent: wide, generation: 1, at: Clock.at(1))
    XCTAssertLessThanOrEqual(widest.count, SignalSpool.maxLineBytes + 1)
    let wideReader = SignalSpoolReader(agent: nil, generation: 1, subscription: testAccount)
    guard case .hook(let widestHook) = wideReader.read(line: widest, now: Clock.at(1)) else { return XCTFail("not a hook line") }
    XCTAssertEqual(widestHook.agentID, String(repeating: "\u{1}", count: ClaudeHookProjection.maxAgentIDBytes))
  }

  // MARK: B — a line with an agent id is not the pane's main chain

  /// ⟲ V1m line 19 as Claude 2.1.296 wrote it (`agent_id`, the main session's ids): a sub-agent's failure, never
  /// the pane's failed turn.
  func testV1mLine19IsASubAgentsFailure() throws {
    let rows = try Fixture.lines("claude/v1m-hook-stdin-2.1.296.jsonl")
    let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: rows[18]) as? [String: Any])
    XCTAssertEqual(row["event"] as? String, "StopFailure")
    XCTAssertEqual((row["stdin_keys"] as? [String])?.first, "agent_id")
    let stdin = try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["stdin"]))
    let line = ClaudeHookProjection.line(stdin: stdin, event: "StopFailure", agent: testAgent, generation: 1, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(1)) else { return XCTFail("not a hook line") }

    XCTAssertEqual(hook.agentID, "<agent-id>")
    XCTAssertEqual(hook.promptID, "00000000-0000-4000-8000-000000007108", "the main session's prompt id")
    XCTAssertEqual(
      hook.signal.kind,
      subAgentSignal(.failed(TurnFailure(error: "authentication_failed", kind: .other)), agent: "<agent-id>"))
  }

  /// ⟲ A sub-agent's "Prompt is too long" (synthetic: V1m line 19's keys with the overflow error) during the
  /// pane's own turn: the turn runs on, nothing blocks, no context is full.
  func testASubAgentsOverflowChangesNothingOfTheMainTurn() throws {
    let failure = try hook("StopFailure", overflow(), at: 30).signal
    XCTAssertEqual(failure.kind, subAgentSignal(.failed(overflowFailure)))
    let before = working()

    let after = before.applying(failure)

    XCTAssertEqual(after.state, .working)
    XCTAssertNil(after.block)
    XCTAssertEqual(holds(after, now: 31), [.agentWorking])
    XCTAssertTrue(after.isTurnOpen)
    XCTAssertEqual(after.recentSignals, before.recentSignals, "not one of the pane's own signals")
    XCTAssertEqual(after.subAgents.lastSignalAt, Clock.at(30))
  }

  /// ⟲ The same line with the pane idle at its prompt (the 4 real cases): it stays at its prompt.
  func testATeammatesOverflowLeavesAnIdlePaneAtItsPrompt() throws {
    let failure = try hook("StopFailure", overflow(agent: Self.teammate), at: 600).signal
    let idle = AgentInputStateMachine.claudeAtPrompt()

    let after = idle.applying(failure)

    XCTAssertEqual(after.state, idle.state)
    XCTAssertNil(after.block)
    XCTAssertEqual(holds(after, now: 601), [])
    XCTAssertEqual(after.lastCleanTurnEndAt, idle.lastCleanTurnEndAt)
  }

  /// ⟲ A sub-agent's `rate_limit` is no limit hit of the pane, and a failure stamped anywhere never ends a turn.
  func testASubAgentsRateLimitIsNoLimitHitOfThePane() throws {
    let limit = try hook("StopFailure", ["error": "rate_limit", "agent_id": Self.subAgent], at: 8).signal
    guard case .subAgent = limit.kind else { return XCTFail("\(limit.kind)") }
    let after = working().applying(limit)
    XCTAssertEqual(after.state, .working)
    XCTAssertNil(after.block)
  }

  /// ⟲ The events Claude 2.1.296 never sends with an agent id: one that comes with one is never a session start
  /// or end, a prompt, a turn end, a notice or a compaction of the pane. CommandOS can't say what it means, so
  /// it holds until the next clean turn end (fail closed).
  func testAnyOtherEventWithAnAgentIDIsNeverThePanesOwn() throws {
    let events: [(String, [String: Any])] = [
      ("SessionStart", ["source": "startup"]), ("SessionStart", ["source": "compact"]),
      ("UserPromptSubmit", ["prompt_id": "p9", "prompt": "do it"]),
      ("UserPromptSubmit", ["prompt_id": "p9", "prompt": "<task-notification>\n<task-id>t1</task-id>\n</task-notification>"]),
      ("Notification", ["notification_type": "permission_prompt"]), ("Notification", ["notification_type": "idle_prompt"]),
      ("PreCompact", ["trigger": "auto"]), ("PostCompact", ["trigger": "auto"]),
      ("Stop", ["prompt_id": "p1", "last_assistant_message": "done", "background_tasks": []]),
      ("SessionEnd", ["reason": "prompt_input_exit"]),
    ]
    for (event, fields) in events {
      let hook = try hook(event, fields.merging(["agent_id": Self.subAgent]) { $1 }, at: 8)
      guard case .unrecognized(let reason) = hook.signal.kind else { return XCTFail("\(event): \(hook.signal.kind)") }
      XCTAssertTrue(reason.contains("for a sub-agent"), reason)
      let after = working().applying(hook.signal)
      XCTAssertEqual(after.state, .unknown(reason), event)
      XCTAssertTrue(after.isTurnOpen, "\(event): the pane's own turn is still open")
      XCTAssertNil(after.lastCleanTurnEndAt.flatMap { $0 >= Clock.at(8) ? $0 : nil }, "\(event): no turn end")
    }
  }

  /// ⟲ Only the pane's own hooks count for the version self-check: a `Stop` with an agent id is not the pane's.
  func testALineWithAnAgentIDIsNoSelfCheckSighting() throws {
    let check = SignalSelfCheck(provider: .claude, expectsStatusLine: false)
      .observing(try hook("Stop", ["prompt_id": "p1", "last_assistant_message": "x", "background_tasks": [], "agent_id": Self.subAgent, "transcript_path": "/private/tmp/t.jsonl"]))
      .observing(try hook("SessionStart", ["source": "startup", "agent_id": Self.subAgent, "transcript_path": "/private/tmp/t.jsonl"]))
    guard case .pending(let waiting) = check.result else { return XCTFail("\(check.result)") }
    XCTAssertTrue(waiting.contains("a Stop hook"), "\(waiting)")
    XCTAssertTrue(waiting.contains("a SessionStart hook"), "\(waiting)")
  }

  /// ⟲ A sub-agent's line never names the pane's transcript: only the main chain's does.
  func testALineWithAnAgentIDNamesNoTranscript() throws {
    let folder = try folder()
    try append(folder, "PreToolUse", at: 1, ["tool_name": "Bash", "agent_id": Self.subAgent, "transcript_path": folder.path("agent.jsonl")])
    let first = pane(folder).draining(now: Clock.at(2)).signals
    XCTAssertNil(first.cliFilePath)

    try append(folder, "SessionStart", at: 3, ["source": "startup", "transcript_path": folder.path("main.jsonl")])
    try append(folder, "PostToolUse", at: 4, ["tool_name": "Bash", "agent_id": Self.subAgent, "transcript_path": folder.path("agent.jsonl")])
    XCTAssertEqual(first.draining(now: Clock.at(5)).signals.cliFilePath, folder.path("main.jsonl"))
  }

  // MARK: The kept case — a failed compaction

  /// ⟲ V1m z5c as Claude wrote it: a typed `/compact` fires `PreCompact`, and when its own request fails, a
  /// `StopFailure` with an agent id — the only word that the compaction is over. It ends the compaction as a
  /// failed turn.
  func testV1mFailedCompactionEndsAsAFailedTurn() throws {
    let rows = try Fixture.lines("claude/v1m-hook-stdin-2.1.296.jsonl").map {
      try XCTUnwrap(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
    }
    let folder = try folder()
    try append(folder, "SessionStart", at: 0, ["source": "startup"])
    try append(folder, "UserPromptSubmit", at: 1, ["prompt_id": "p0", "prompt": "plain"])
    try append(folder, "Stop", at: 2, ["prompt_id": "p0", "last_assistant_message": "ok", "background_tasks": []])
    for (index, at) in [(17, 62.848), (18, 62.889)] {
      XCTAssertEqual(rows[index]["run"] as? String, "z5c-isolated")
      let stdin = try XCTUnwrap(rows[index]["stdin"] as? [String: Any]).merging(["transcript_path": NSNull()]) { $1 }
      try append(folder, try XCTUnwrap(rows[index]["event"] as? String), at: at, stdin)
    }

    let drained = pane(folder).draining(now: Clock.at(63))

    XCTAssertEqual(drained.signals.machine.state, .turnFailed(error: "authentication_failed"))
    XCTAssertFalse(drained.signals.machine.isTurnOpen, "the compaction is over")
    let failed = AgentSignal.Kind.turnFailed(TurnFailure(error: "authentication_failed", kind: .other))
    let kinds = drained.events.compactMap { event -> AgentSignal.Kind? in
      if case .signal(let signal) = event { return signal.kind }
      return nil
    }
    XCTAssertEqual(kinds.suffix(2), [.compactionStarted, failed], "every reader of the pane's signals sees the same failed turn")
  }

  /// ⟲ The kept case never says more than "the compaction failed": with the overflow error (or a limit's) it is
  /// still a failed turn of kind `other` — a line with an agent id never makes the pane's context full.
  func testAFailedCompactionWithAnOverflowErrorIsNeverAFullContext() throws {
    for fields in [overflow(agent: "fake-compaction-request"), ["error": "rate_limit", "agent_id": "fake-compaction-request"]] {
      let folder = try folder()
      try append(folder, "SessionStart", at: 0, ["source": "startup"])
      try append(folder, "PreCompact", at: 5, ["trigger": "manual", "prompt_id": "p1"])
      try append(folder, "StopFailure", at: 6, fields)

      let machine = pane(folder).draining(now: Clock.at(7)).signals.machine

      XCTAssertEqual(machine.state, .turnFailed(error: fields["error"] as? String ?? ""))
      XCTAssertEqual(machine.block?.kind, .other)
    }
  }

  /// ⟲ A compaction that fails again under the same agent id ends again: only a tool call or a permission
  /// request makes an agent id a working sub-agent's, never its own earlier failure — one read outside a
  /// compaction either.
  func testASecondFailedCompactionUnderTheSameAgentIDEndsToo() throws {
    let folder = try folder()
    try append(folder, "SessionStart", at: 0, ["source": "startup"])
    try append(folder, "StopFailure", at: 1, ["error": "overloaded", "agent_id": "fake-compaction-request"])
    let early = pane(folder).draining(now: Clock.at(2)).signals.machine
    XCTAssertNil(early.block, "outside a compaction it ends nothing")
    XCTAssertEqual(early.subAgents.agents.map(\.hasUsedTools), [false])
    try append(folder, "PreCompact", at: 5, ["trigger": "manual", "prompt_id": "p1"])
    try append(folder, "StopFailure", at: 6, ["error": "overloaded", "agent_id": "fake-compaction-request"])
    let first = pane(folder).draining(now: Clock.at(7)).signals
    XCTAssertEqual(first.machine.state, .turnFailed(error: "overloaded"))

    try append(folder, "PreCompact", at: 20, ["trigger": "manual", "prompt_id": "p2"])
    let compacting = first.draining(now: Clock.at(21)).signals
    XCTAssertTrue(compacting.machine.isTurnOpen)
    try append(folder, "StopFailure", at: 22, ["error": "overloaded", "agent_id": "fake-compaction-request"])
    let second = compacting.draining(now: Clock.at(23)).signals

    XCTAssertFalse(second.machine.isTurnOpen, "the second compaction is over too")
    XCTAssertEqual(second.machine.block?.since, Clock.at(6), "one failed turn, reported twice")
  }

  /// ⟲ In any other phase the same failure is the sub-agent's own: at the prompt, in a turn, after the
  /// compaction finished. A sub-agent that works (it called a tool) is never the compaction's own request,
  /// even while the pane compacts. And only the owner's own `/compact` is ended this way: an automatic
  /// compaction runs inside the pane's turn, which goes on or ends with its own signals.
  func testAFailureWithAnAgentIDEndsNothingOutsideACompactionOfItsOwn() throws {
    let phases: [(String, [(String, [String: Any])], AgentInputState)] = [
      ("at the prompt", [("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"]), ("Stop", ["prompt_id": "p1", "last_assistant_message": "ok", "background_tasks": []])], .atPrompt(since: Clock.at(2))),
      ("in a turn", [("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"])], .working),
      ("compacted", [("PreCompact", ["trigger": "manual"]), ("PostCompact", ["trigger": "manual"])],
       .unknown(InjectionHold.compactionUnconfirmed.text)),
      ("compacting for /compact, a working sub-agent", [("PreToolUse", ["tool_name": "Read", "agent_id": Self.subAgent]), ("PreCompact", ["trigger": "manual"])], .working),
      ("an automatic compaction in the pane's turn", [("UserPromptSubmit", ["prompt_id": "p1", "prompt": "x"]), ("PreCompact", ["trigger": "auto"])], .working),
      ("a compaction with no trigger named", [("PreCompact", [:])], .working),
    ]
    for (name, lines, state) in phases {
      let folder = try folder()
      try append(folder, "SessionStart", at: 0, ["source": "startup"])
      for (offset, line) in lines.enumerated() { try append(folder, line.0, at: Double(offset + 1), line.1) }
      try append(folder, "StopFailure", at: 10, overflow())

      let drained = pane(folder).draining(now: Clock.at(11))

      XCTAssertEqual(drained.signals.machine.state, state, name)
      XCTAssertNil(drained.signals.machine.block, name)
      XCTAssertTrue(drained.events.contains(.signal(AgentSignal(generation: 1, at: Clock.at(10), kind: subAgentSignal(.failed(overflowFailure))))), name)
    }
  }

  // MARK: C — a sub-agent's tool calls, and "sub-agents are alive"

  /// ⟲ A teammate's tool call on an idle pane: the pane stays at its prompt and takes a write; the sub-agents'
  /// own signal says they are alive, by agent.
  func testATeammatesToolCallLeavesAnIdlePaneAtItsPromptAndShowsItAlive() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    XCTAssertNil(idle.subAgents.lastSignalAt)
    XCTAssertFalse(idle.subAgents.isActive(within: 60, now: Clock.at(70)))

    let after = idle.applying([
      try hook("PreToolUse", ["tool_name": "Bash", "agent_id": Self.teammate, "agent_type": "lane-x"], at: 60).signal,
      try hook("PostToolUse", ["tool_name": "Bash", "agent_id": Self.teammate, "agent_type": "lane-x"], at: 61).signal,
      try hook("PreToolUse", ["tool_name": "Read", "agent_id": Self.subAgent], at: 50).signal,
    ])

    XCTAssertEqual(after.state, idle.state)
    XCTAssertEqual(holds(after, now: 3_600), [], "an hour later the idle pane still takes a write")
    XCTAssertFalse(after.isTurnOpen)
    XCTAssertEqual(after.turnSettle(now: Clock.at(62)), .settled)
    XCTAssertEqual(after.recentSignals, idle.recentSignals, "a busy teammate stops no paste's Enter")
    XCTAssertEqual(after.subAgents.lastSignalAt, Clock.at(61))
    XCTAssertEqual(after.subAgents.agents.map(\.agentID), [Self.subAgent, Self.teammate], "by newest line, oldest first")
    XCTAssertTrue(after.subAgents.isActive(within: 60, now: Clock.at(100)))
    XCTAssertFalse(after.subAgents.isActive(within: 60, now: Clock.at(200)))
  }

  /// ⟲ review-install S2: the lead's `Stop` waits up to 10 s for word of its turn's end (his orchestrator
  /// sessions write no `turn_duration`). A teammate's tool hook inside that wait carries the LEAD's prompt id
  /// (V1n, live) — and says nothing of that `Stop`: it stays in place and lapses into a clean turn end. Read as
  /// the lead's own work it dropped the `Stop`, and the idle lead read Working for good.
  func testATeammatesToolCallInsideTheStopWaitLeavesTheStopInPlace() throws {
    let folder = try folder()
    let transcript = folder.path("transcript.jsonl")
    try folder.write(
      "transcript.jsonl",
      #"{"type":"user","isSidechain":false,"promptId":"p1","timestamp":"\#(transcriptStamp(Clock.at(1)))","message":{"role":"user","content":"run the lanes"}}"# + "\n")
    try append(folder, "SessionStart", at: 0, ["source": "startup", "transcript_path": transcript])
    try append(folder, "UserPromptSubmit", at: 1, ["prompt_id": "p1", "prompt": "run the lanes", "transcript_path": transcript])
    try append(
      folder, "Stop", at: 5,
      ["prompt_id": "p1", "last_assistant_message": "Lanes dispatched.", "transcript_path": transcript,
       "background_tasks": [["id": "t00000001", "type": "teammate", "status": "running", "description": "lane"]]])
    for (event, at) in [("PreToolUse", 8.0), ("PostToolUse", 9.0)] {
      try append(
        folder, event, at: at,
        ["prompt_id": "p1", "tool_name": "Read", "agent_id": Self.teammate, "agent_type": "lane-x", "transcript_path": transcript])
    }

    let waiting = pane(folder).draining(now: Clock.at(10)).signals
    XCTAssertEqual(waiting.machine.state, .working, "inside the wait the turn still reads as running")
    XCTAssertNil(waiting.machine.lastCleanTurnEndAt)

    let lapsed = waiting.draining(now: Clock.at(5 + ClaudeStopConfirmation.confirmSeconds + 1)).signals
    XCTAssertEqual(lapsed.machine.state, .atPrompt(since: Clock.at(5)), "the lead's turn end is applied")
    XCTAssertEqual(lapsed.machine.lastCleanTurnEndAt, Clock.at(5))
    XCTAssertEqual(lapsed.machine.subAgents.lastSignalAt, Clock.at(9))
  }

  /// ⟲ A resumed session stays fresh through a sub-agent's line, and one after the exit changes nothing.
  func testASubAgentsLineIsNoTurnActivityOfThePane() throws {
    let tool = try hook("PreToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 2).signal
    let resumed = AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([tool, signal(.sessionStarted(.resume), at: 3)])
    XCTAssertEqual(resumed.state, .atPrompt(since: Clock.at(3)), "`resume` is fresh: no turn of the pane's own came before it")

    let exited = AgentInputStateMachine.claudeAtPrompt().applying(signal(.sessionEnded(reason: "prompt_input_exit"), at: 6))
    XCTAssertEqual(exited.applying(tool).subAgents, exited.subAgents)
  }

  /// ⟲ The one thing of a sub-agent that reaches the pane's keys: its permission prompt shows in this pane, and
  /// an Enter would answer it (C0). It holds writes until that sub-agent's `PostToolUse` of that tool; no other
  /// line ends it — not another tool of its own, not another sub-agent's.
  func testASubAgentsPermissionPromptHoldsThePaneUntilItsToolRan() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    XCTAssertEqual(request.kind, subAgentSignal(.permissionRequested(tool: "Bash")))
    let asked = AgentInputStateMachine.claudeAtPrompt().applying(request)

    XCTAssertEqual(asked.state, .awaitingPermission)
    XCTAssertEqual(holds(asked, now: 70), [.permissionPrompt])
    XCTAssertFalse(asked.isTurnOpen, "the pane's own phase did not move")

    let others = asked.applying([
      try hook("PostToolUse", ["tool_name": "Read", "agent_id": Self.subAgent], at: 61).signal,
      try hook("PreToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 62).signal,
      try hook("PostToolUse", ["tool_name": "Bash", "agent_id": Self.teammate], at: 63).signal,
    ])
    XCTAssertEqual(holds(others, now: 70), [.permissionPrompt])

    let ran = others.applying(try hook("PostToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 64).signal)
    XCTAssertEqual(holds(ran, now: 70), [])
    XCTAssertEqual(ran.state, AgentInputStateMachine.claudeAtPrompt().state)
  }

  /// ⟲ An Enter typed while a sub-agent's prompt shows answers the prompt: no draft, no prompt input. The hold
  /// stays: only that sub-agent's tool run or failure, or the pane's own turn end, takes it away.
  func testAnEnterAnswersASubAgentsPrompt() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let asked = AgentInputStateMachine.claudeAtPrompt().applying(request)

    let answered = asked.recordingUserInput(at: Clock.at(61), isSubmitKey: true)
    XCTAssertNil(answered.lastPromptInputAt)
    XCTAssertNil(answered.unsentInput(now: Clock.at(70)))
    XCTAssertEqual(holds(answered, now: 70), [.permissionPrompt])
  }

  /// ⟲ review-cl4 R3: an Enter recorded at or after a sub-agent's permission prompt — its hook line read a moment
  /// later — is that prompt's answer, not a draft's Enter: it leaves no "you pressed Enter" hold behind.
  func testAnEnterAtOrAfterASubAgentsPromptIsThatPromptsAnswer() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let typedFirst = AgentInputStateMachine.claudeAtPrompt().recordingUserInput(at: Clock.at(60.5), isSubmitKey: true)
    XCTAssertEqual(typedFirst.unsentInput(now: Clock.at(70)), .unseenEnter, "before the prompt's line is read")

    let asked = typedFirst.applying(request)

    XCTAssertNil(asked.unsentInput(now: Clock.at(70)))
    XCTAssertEqual(holds(asked, now: 70), [.permissionPrompt])
  }

  /// ⟲ review-cl4 R2: a sub-agent whose request failed (its `StopFailure`) asks nothing any more: its own
  /// permission request ends. Another agent's failure ends nothing of it.
  func testAFailedSubAgentEndsItsOwnPermissionRequest() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let asked = AgentInputStateMachine.claudeAtPrompt().applying(request)

    let other = asked.applying(try hook("StopFailure", ["error": "overloaded", "agent_id": Self.teammate], at: 61).signal)
    XCTAssertEqual(holds(other, now: 70), [.permissionPrompt])

    let failed = asked.applying(try hook("StopFailure", ["error": "overloaded", "agent_id": Self.subAgent], at: 61).signal)
    XCTAssertEqual(holds(failed, now: 70), [])
    XCTAssertFalse(failed.subAgents.hasOpenPermissionRequest)
  }

  /// OPEN (review-cl4 SHOULD-B a): the pane's own turn end — clean or failed — takes a sub-agent's prompt hold
  /// away EARLY, though that prompt may still show. Its real ends are Claude's `PermissionDenied`,
  /// `PostToolUseFailure` and `SubagentStop`; CommandOS registers only the last (cl5a), and reads no prompt's end
  /// from it (`SubAgentWatch.note`). Until then what stands behind
  /// the released hold is Claude's own 6 s notice and the paste's echo check. One asked after the turn end stands.
  func testTheLeadsOwnTurnEndEndsASubAgentsPromptHoldEarlyThoughThePromptMayStillShow() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let asked = AgentInputStateMachine.claudeAtPrompt().applying(request)

    let ended = asked.applying([signal(promptIn, at: 62), signal(cleanStop, at: 63)])
    XCTAssertEqual(holds(ended, now: 70), [])
    let failed = asked.applying([signal(promptIn, at: 62), signal(.turnFailed(TurnFailure(error: "overloaded", kind: .other)), at: 63)])
    XCTAssertEqual(holds(failed, now: 70), [.turnFailed(error: "overloaded")])
    let later = ended.applying(try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 64).signal)
    XCTAssertEqual(holds(later, now: 70), [.permissionPrompt], "one asked after the turn end stands")
  }

  /// OPEN (review-cl4 SHOULD-B c): a DENIED prompt fires no `PostToolUse`, so nothing of the sub-agent ends its
  /// request — not its next tool calls either. The hold stays until the pane's own next turn end.
  func testADeniedSubAgentPromptHoldsUntilTheLeadsNextTurnEnd() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let denied = AgentInputStateMachine.claudeAtPrompt().applying([
      request,
      try hook("PreToolUse", ["tool_name": "Read", "agent_id": Self.subAgent], at: 70).signal,
      try hook("PostToolUse", ["tool_name": "Read", "agent_id": Self.subAgent], at: 71).signal,
    ])
    XCTAssertEqual(holds(denied, now: 3_600), [.permissionPrompt], "an hour later it still holds")

    let ended = denied.applying([signal(.automaticPrompt(promptID: "p2"), at: 3_700), signal(.turnEnded(TurnEnd(promptID: "p2")), at: 3_705)])
    XCTAssertEqual(holds(ended, now: 3_710), [])
  }

  // MARK: Claude's unmarked prompt notice (review-cl4 SHOULD-B b, review-H SHOULD 2)

  private var promptNotice: AgentSignal.Kind { .notice(.permissionPrompt) }

  /// ⟲ E4: an idle lead. A teammate asks for a permission (its `PermissionRequest` has the agent id); Claude's
  /// notice 6 s later has none. With that request on record the notice is that prompt's: the lead's phase does
  /// not move. The owner says Yes, the tool runs — and the lead is NOT left in a dialog.
  func testAPromptNoticeWithASubAgentsRequestOpenIsThatPromptsNotice() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let asked = idle.applying([
      try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.teammate], at: 20).signal, signal(promptNotice, at: 26),
    ])
    XCTAssertEqual(asked.state, .awaitingPermission)
    XCTAssertFalse(asked.isTurnOpen, "no turn of the lead's own opened")
    XCTAssertEqual(asked.turnSettle(now: Clock.at(27)), .settled)
    XCTAssertEqual(holds(asked, now: 27), [.permissionPrompt])

    let approved = asked.applying(try hook("PostToolUse", ["tool_name": "Bash", "agent_id": Self.teammate], at: 30).signal)
    XCTAssertEqual(approved.state, idle.state, "an hour later too: no dialog is left behind")
    XCTAssertEqual(holds(approved, now: 3_631), [])
    XCTAssertFalse(approved.isTurnOpen)
  }

  /// ⟲ The notice with NO request on record (the lead's own turn end cleared it, or its line never came): still
  /// not the lead's own — it has no tool call pending — so no phase moves. Whose prompt it is can't be told, so
  /// it holds writes until the owner's next proven prompt in the pane: not an agent's tool line, not a turn
  /// Claude starts on its own.
  func testAPromptNoticeWithNoRequestOnRecordHoldsUntilTheOwnersNextProvenPrompt() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let noticed = idle.applying(signal(promptNotice, at: 26))
    XCTAssertEqual(noticed.state, .awaitingPermission)
    XCTAssertFalse(noticed.isTurnOpen)
    XCTAssertEqual(holds(noticed, now: 27), [.permissionPrompt])

    let agentRan = noticed.applying(try hook("PostToolUse", ["tool_name": "Bash", "agent_id": Self.teammate], at: 30).signal)
    XCTAssertEqual(holds(agentRan, now: 31), [.permissionPrompt])
    let claudesTurn = agentRan.applying([signal(.automaticPrompt(promptID: "p2"), at: 40), signal(.turnEnded(TurnEnd(promptID: "p2")), at: 45)])
    XCTAssertEqual(holds(claudesTurn, now: 50), [.permissionPrompt], "a turn Claude started proves nothing of the keys")
    // A cron fire's prompt looks typed, but no key of the owner's sent it.
    let ownTurn = claudesTurn.applying([signal(.promptSubmitted(promptID: "p-cron", markers: []), at: 52), signal(.turnEnded(TurnEnd(promptID: "p-cron")), at: 55)])
    XCTAssertNil(ownTurn.lastSubmission?.userEnterAt)
    XCTAssertEqual(holds(ownTurn, now: 58), [.permissionPrompt], "a prompt with no Enter of the owner's proves nothing either")

    // The owner answers the prompt (an Enter), then types a prompt and sends it: that Enter is the prompt's own.
    let answered = ownTurn.recordingUserInput(at: Clock.at(60), isSubmitKey: true)
    let typed = answered.recordingUserInput(at: Clock.at(70), isSubmitKey: false).recordingUserInput(at: Clock.at(71), isSubmitKey: true)
    let sent = typed.applying([signal(.promptSubmitted(promptID: "p3", markers: []), at: 71.1), signal(.turnEnded(TurnEnd(promptID: "p3")), at: 75)])
    XCTAssertNotNil(sent.lastSubmission?.userEnterAt, "the owner's own Enter sent it")
    XCTAssertEqual(holds(sent, now: 80), [])
  }

  /// ⟲ E5: a FULL lead — its own turn truly overflowed — keeps its "context full" reading through the notice: no
  /// turn opens, nothing reads busy, the look settles.
  func testAFullLeadKeepsItsFullContextThroughAPromptNotice() {
    let full = TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))
    let overflowed = working().applying(signal(.turnFailed(full), at: 8))

    let noticed = overflowed.applying(signal(promptNotice, at: 30))

    XCTAssertEqual(noticed.state, .contextExhausted(ContextExhaustion(source: .failedTurn)))
    XCTAssertFalse(noticed.isTurnOpen)
    XCTAssertEqual(noticed.turnSettle(now: Clock.at(3_631)), .settled)
  }

  /// ⟲ The control: the pane's own tool call is pending (its `PreToolUse`, no `PostToolUse` yet) — the notice is
  /// its own dialog, as before. With none pending, mid-turn too, it is not.
  func testThePanesOwnPendingToolCallMakesTheNoticeItsOwnDialog() {
    let pending = working()  // a prompt, then its `PreToolUse`
    let own = pending.applying(signal(.notice(.elicitationDialog), at: 8))
    XCTAssertEqual(own.state, .awaitingPermission)
    XCTAssertTrue(own.isTurnOpen)
    XCTAssertEqual(holds(own, now: 9), [.elicitationDialog])
    XCTAssertFalse(own.subAgents.hasOpenPermissionRequest)

    let done = pending.applying(signal(.toolFinished(name: "Agent"), at: 8))
    let notOwn = done.applying(signal(promptNotice, at: 9))
    XCTAssertEqual(holds(notOwn, now: 10), [.agentWorking, .permissionPrompt], "the lead's turn runs on; the prompt holds beside it")
    XCTAssertTrue(notOwn.subAgents.hasOpenPermissionRequest)

    // A tool call of an EARLIER turn that never finished (it failed: no `PostToolUse`) is not pending in the next.
    let nextTurn = AgentInputStateMachine.claudeAtPrompt().applying(signal(.automaticPrompt(promptID: "p2"), at: 6))
    let stale = nextTurn.applying(signal(promptNotice, at: 7))
    XCTAssertTrue(stale.subAgents.hasOpenPermissionRequest, "the turn before left no tool call pending")
    XCTAssertEqual(stale.turnSettle(now: Clock.at(8)), .backgroundTaskTurnRunning, "its phase did not move to a dialog")
    XCTAssertEqual(stale.state, .awaitingPermission)
  }

  /// ⟲ The notice inside the 10 s wait of the lead's `Stop` tells that `Stop` nothing: it stays, and lapses into
  /// the lead's clean turn end. Read as the turn's own it dropped the `Stop`.
  func testAPromptNoticeInsideTheStopWaitLeavesTheStopInPlace() throws {
    let folder = try folder()
    let transcript = folder.path("transcript.jsonl")
    try folder.write(
      "transcript.jsonl",
      #"{"type":"user","isSidechain":false,"promptId":"p1","timestamp":"\#(transcriptStamp(Clock.at(1)))","message":{"role":"user","content":"run the lanes"}}"# + "\n")
    try append(folder, "SessionStart", at: 0, ["source": "startup", "transcript_path": transcript])
    try append(folder, "UserPromptSubmit", at: 1, ["prompt_id": "p1", "prompt": "run the lanes", "transcript_path": transcript])
    try append(folder, "Stop", at: 5, ["prompt_id": "p1", "last_assistant_message": "Lanes run.", "background_tasks": [], "transcript_path": transcript])
    try append(folder, "Notification", at: 8, ["notification_type": "permission_prompt", "prompt_id": "p1", "transcript_path": transcript])

    let waiting = pane(folder).draining(now: Clock.at(10)).signals
    XCTAssertNil(waiting.machine.lastCleanTurnEndAt, "the Stop still waits")
    let lapsed = waiting.draining(now: Clock.at(5 + ClaudeStopConfirmation.confirmSeconds + 1)).signals

    XCTAssertEqual(lapsed.machine.lastCleanTurnEndAt, Clock.at(5), "the lead's turn end is applied")
    XCTAssertFalse(lapsed.machine.isTurnOpen)
    XCTAssertEqual(lapsed.machine.state, .awaitingPermission, "the prompt holds writes; no turn is open")
  }

  /// ⟲ A sub-agent's permission prompt asks the owner, as the pane's own does: it alerts. Its tool calls ask
  /// nothing.
  func testASubAgentsPermissionPromptAsksTheOwner() throws {
    let request = try hook("PermissionRequest", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 60).signal
    let tool = try hook("PreToolUse", ["tool_name": "Bash", "agent_id": Self.subAgent], at: 61).signal
    XCTAssertTrue(PaneSignalEvent.signal(request).asksOwner)
    XCTAssertFalse(PaneSignalEvent.signal(tool).asksOwner)
  }

  // MARK: D, H — the look before a retire

  /// ⟲ Defense in depth: any open Claude turn runs at the look — its work, a dialog, a compaction, one just
  /// compacted. The rotation may have asked the agent for nothing (a CommandOS-built handoff), and a turn can
  /// start with no prompt for A9 to hear. A turn that is over (a true overflow's `StopFailure` ended it) is
  /// settled, and so is a pane between turns.
  func testAnOpenClaudeTurnRunsAtTheLook() {
    let open = working()
    XCTAssertEqual(open.turnSettle(now: Clock.at(8)), .turnRunning)
    let compacted = open.applying([signal(.compactionStarted, at: 8), signal(.compactionFinished(postTokens: nil), at: 9)])
    XCTAssertEqual(compacted.turnSettle(now: Clock.at(10)), .turnRunning)
    XCTAssertTrue(compacted.isTurnOpen)
    let atADialog = open.applying(signal(.permissionRequested(tool: "Bash"), at: 8))
    XCTAssertEqual(atADialog.turnSettle(now: Clock.at(9)), .turnRunning)

    let full = TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))
    let overflowed = open.applying(signal(.turnFailed(full), at: 8))
    XCTAssertEqual(overflowed.state, .contextExhausted(ContextExhaustion(source: .failedTurn)))
    XCTAssertEqual(overflowed.turnSettle(now: Clock.at(9)), .settled, "a true overflow still rotates")
    XCTAssertFalse(overflowed.isTurnOpen)

    let ownTurn = AgentInputStateMachine.claudeAtPrompt().applying(signal(.automaticPrompt(promptID: "p2"), at: 6))
    XCTAssertEqual(ownTurn.turnSettle(now: Clock.at(7)), .backgroundTaskTurnRunning)
    XCTAssertEqual(AgentInputStateMachine.claudeAtPrompt().turnSettle(now: Clock.at(7)), .settled)
  }

  /// The pane after a handoff request's turn: its prompt, its `Stop` — confirmed by the transcript's
  /// `turn_duration` — then a user record with the SAME prompt id and no `turnOrigin` (how a teammate's idle
  /// notice reaches the lead, V1n rows 72–75: no `UserPromptSubmit` at all), then `tool`: one hook line.
  private func afterAHandoffTurn(_ folder: TempFolder, tool: [String: Any]) throws -> AgentPaneSignals {
    let transcript = folder.path("transcript.jsonl")
    let user = { (at: TimeInterval, text: String) in
      #"{"type":"user","isSidechain":false,"promptId":"req","timestamp":"\#(transcriptStamp(Clock.at(at)))","message":{"role":"user","content":"\#(text)"}}"# + "\n"
    }
    try folder.write("transcript.jsonl", user(1, "write the handoff") + turnDurationLine(at: Clock.at(5.1)))
    try append(folder, "SessionStart", at: 0, ["source": "startup", "transcript_path": transcript])
    try append(folder, "UserPromptSubmit", at: 1, ["prompt_id": "req", "prompt": "write the handoff", "transcript_path": transcript])
    try append(
      folder, "Stop", at: 5,
      ["prompt_id": "req", "last_assistant_message": "the handoff", "background_tasks": [], "transcript_path": transcript])
    let captured = pane(folder).draining(now: Clock.at(6)).signals
    XCTAssertEqual(captured.machine.state, .atPrompt(since: Clock.at(5)), "the handoff turn's own end is confirmed")
    XCTAssertEqual(captured.machine.turnSettle(now: Clock.at(6)), .settled, "the look right after it settles")

    try folder.append("transcript.jsonl", user(7, "the teammate is idle"))
    try append(folder, "PreToolUse", at: 8, tool.merging(["prompt_id": "req", "tool_name": "Bash", "transcript_path": transcript]) { $1 })
    return captured.draining(now: Clock.at(9)).signals
  }

  /// ⟲ review-rot4, the live shape: after the handoff turn ended, the lead starts a turn with NO
  /// `UserPromptSubmit`, and its own tool line (no `agent_id`) shows it working. The last look must not settle:
  /// what the lead does now is in no handoff.
  func testATurnWithNoPromptAfterTheHandoffRunsAtTheLastLook() throws {
    let working = try afterAHandoffTurn(try folder(), tool: [:])
    XCTAssertEqual(working.machine.state, .working)
    XCTAssertEqual(working.machine.turnSettle(now: Clock.at(9)), .turnRunning)
  }

  /// ⟲ The control: the same sequence with a sub-agent's tool line (`agent_id`). It is kept out of the pane's
  /// phase, so the lead still sits at its handoff turn's end, and the look settles.
  func testASubAgentsToolLineAfterTheHandoffStillSettles() throws {
    let idle = try afterAHandoffTurn(try folder(), tool: ["agent_id": Self.teammate, "agent_type": "lane-x"])
    XCTAssertEqual(idle.machine.state, .atPrompt(since: Clock.at(5)))
    XCTAssertEqual(idle.machine.turnSettle(now: Clock.at(9)), .settled)
    XCTAssertEqual(idle.machine.subAgents.lastSignalAt, Clock.at(8))
  }
}
