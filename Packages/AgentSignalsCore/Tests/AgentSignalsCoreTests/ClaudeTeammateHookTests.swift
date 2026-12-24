import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// cl5a — the hook lines of a Claude team, as Claude 2.1.302 sends them (lane-v1o,
/// docs/evidence/v1o-claude-team-footer-2026-10-18.md, `claude/v1o-hook-stdin-2.1.302-team.jsonl`). CommandOS
/// registers `TeammateIdle` and `SubagentStop`; each is an agent's line, never the pane's own and never unknown. A
/// teammate's `SendMessage` says whom it sent to, and nothing else of its tool input reaches the spool.
final class ClaudeTeammateHookTests: XCTestCase {
  private static let fixture = "claude/v1o-hook-stdin-2.1.302-team.jsonl"
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)

  // MARK: Support

  /// The whole stdin of the fixture row of `event` in `run` (and `kind`, the tool, when given).
  private func stdin(_ event: String, run: String = "A120", kind: String? = nil) throws -> Data {
    let rows = try Fixture.lines(Self.fixture).compactMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let row = try XCTUnwrap(
      rows.first { $0["event"] as? String == event && $0["run"] as? String == run && (kind == nil || $0["kind"] as? String == kind) },
      "no \(event) \(kind ?? "") in \(run)")
    return try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["stdin"]))
  }

  private func spoolLine(_ stdin: Data, event: String, at seconds: TimeInterval = 1) -> Data {
    ClaudeHookProjection.line(stdin: stdin, event: event, agent: testAgent, generation: 1, at: Clock.at(seconds))
  }

  private func hook(_ stdin: Data, event: String, at seconds: TimeInterval = 1) throws -> ClaudeHookEvent {
    let line = spoolLine(stdin, event: event, at: seconds)
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(seconds)) else {
      XCTFail("not a hook line: \(String(decoding: line, as: UTF8.self))")
      throw Fixture.FixtureError.missing(event)
    }
    return hook
  }

  private func stdin(_ fields: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: fields.merging(["session_id": "s1"]) { old, _ in old })
  }

  // MARK: Projection

  /// ⟲ 2.1.302's agent lines (V1o): `TeammateIdle`, `SubagentStop` (a normal end and an interrupted teammate's, with
  /// no reply), a teammate's `SendMessage` to `main` and to `team-lead`, and its Bash call. Each is that agent's:
  /// idle, stopped, a message to its recipient, a tool that ran.
  func testTheV1oTeamLinesAreTheAgentsOwn() throws {
    let mate = "av1o-mate-FAKE000000000001"
    // Each line names the teammate's `agent_type`: the name it was spawned with.
    let name = "v1o-mate"
    let cases: [(Data, String, AgentSignal.Kind)] = [
      (try stdin("TeammateIdle"), "TeammateIdle", .subAgent(SubAgentSignal(agentID: mate, event: .wentIdle, agentType: name))),
      (try stdin("SubagentStop"), "SubagentStop", .subAgent(SubAgentSignal(agentID: mate, event: .stopped, agentType: name))),
      (
        try stdin("SubagentStop", run: "C120"), "SubagentStop",
        .subAgent(SubAgentSignal(agentID: "av1o-mate-FAKE000000000013", event: .stopped, agentType: name))
      ),
      (
        try stdin("PostToolUse", kind: "SendMessage"), "PostToolUse",
        .subAgent(SubAgentSignal(agentID: mate, event: .messageSent(to: "main"), agentType: name))
      ),
      (
        try stdin("PostToolUse", run: "A80", kind: "SendMessage"), "PostToolUse",
        .subAgent(SubAgentSignal(agentID: "av1o-mate-FAKE000000000005", event: .messageSent(to: "team-lead"), agentType: name))
      ),
      (
        try stdin("PostToolUse", kind: "Bash"), "PostToolUse",
        .subAgent(SubAgentSignal(agentID: mate, event: .toolFinished(name: "Bash"), agentType: name))
      ),
    ]
    for (stdin, event, expected) in cases {
      let hook = try hook(stdin, event: event)
      XCTAssertEqual(hook.signal.kind, expected, event)
      XCTAssertTrue(hook.isAgentScoped, event)
    }
  }

  /// ⟲ The spool line of a `SendMessage` names its recipient and nothing else of the tool's input or response: no
  /// message text, no summary, no routing.
  func testASendMessageLineKeepsOnlyItsRecipient() throws {
    let line = String(decoding: spoolLine(try stdin("PostToolUse", run: "A80", kind: "SendMessage"), event: "PostToolUse"), as: UTF8.self)
    XCTAssertTrue(line.contains(#""message_to":"team-lead""#), line)
    for copied in ["mate-done", "mate done", "summary", "routing", "inbox", "tool_input", "tool_response"] {
      XCTAssertFalse(line.contains(copied), "\(copied) reached the spool: \(line)")
    }
    // Any other tool's input is never read: a Bash call's command has a `to` of its own, and it stays out.
    let bash = String(
      decoding: spoolLine(
        try stdin(["hook_event_name": "PostToolUse", "tool_name": "Bash", "agent_id": "a1", "tool_input": ["to": "x"]]),
        event: "PostToolUse"),
      as: UTF8.self)
    XCTAssertFalse(bash.contains("message_to"), bash)
  }

  /// ⟲ A `SendMessage` whose recipient can't be read — no `to`, or one that is no string — is a message with no
  /// recipient: `to` nil.
  func testASendMessageWithNoReadableRecipientNamesNone() throws {
    for input: [String: Any] in [[:], ["to": 7], ["to": ["team-lead"]]] {
      let hook = try hook(
        try stdin(["hook_event_name": "PostToolUse", "tool_name": "SendMessage", "agent_id": "a1", "tool_input": input]),
        event: "PostToolUse")
      XCTAssertEqual(hook.signal.kind, .subAgent(SubAgentSignal(agentID: "a1", event: .messageSent(to: nil))), "\(input)")
    }
    let lead = try hook(
      try stdin(["hook_event_name": "PostToolUse", "tool_name": "SendMessage", "tool_input": ["to": "v1o-mate"]]),
      event: "PostToolUse")
    XCTAssertEqual(lead.signal.kind, .toolFinished(name: "SendMessage"), "the lead's own SendMessage is its own tool call")
  }

  /// ⟲ review-cl5d LOW-1: a teammate's `SendMessage` line so wide that only the bare line fits keeps its tool's name:
  /// it still reads as a message — to no recipient it can read, so it holds — never as a nameless tool call.
  func testASendMessageThatOnlyFitsBareStillHolds() throws {
    let wide = String(repeating: "\u{1}", count: 300)  // 6 bytes each once escaped
    var fields: [String: Any] = [
      "hook_event_name": "PostToolUse", "tool_name": "SendMessage", "agent_id": "av1o-mate-FAKE000000000001",
      "tool_input": ["to": wide],
    ]
    for key in ["session_id", "prompt_id", "error", "reason", "trigger", "source", "notification_type", "permission_mode"] {
      fields[key] = wide
    }
    let line = spoolLine(try JSONSerialization.data(withJSONObject: fields), event: "PostToolUse", at: 6)
    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    let text = String(decoding: line, as: UTF8.self)
    XCTAssertTrue(text.contains(#""trimmed":true"#) && !text.contains("message_to"), "only the bare line fits")
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(6)) else { return XCTFail("not a hook line") }
    guard case .subAgent(let agent) = hook.signal.kind, case .messageSent(to: nil) = agent.event else {
      return XCTFail("\(hook.signal.kind)")
    }
    let after = AgentInputStateMachine.claudeAtPrompt().applying(hook.signal)
    XCTAssertEqual(after.injectionVerdict(for: .message, now: Clock.at(9), context: openContext()).holds, [.teammateReportDue])
  }

  // MARK: The pane

  /// ⟲ A teammate's `SubagentStop` and `TeammateIdle` on an idle lead: the lead stays at its prompt — never an
  /// unknown signal that holds until the next turn end (review-cl5d S5) — and no sub-agent reads alive for them.
  func testATeammatesStopLeavesAnIdlePaneAtItsPrompt() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    for (event, name) in [("SubagentStop", "SubagentStop"), ("TeammateIdle", "TeammateIdle")] {
      let after = idle.applying(try hook(try stdin(event), event: name, at: 9).signal)
      XCTAssertEqual(after.state, idle.state, event)
      XCTAssertFalse(after.isTurnOpen, event)
      XCTAssertEqual(after.recentSignals, idle.recentSignals, event)
      XCTAssertEqual(after.subAgents, idle.subAgents, "\(event) says the agent stopped, not that it lives")
      XCTAssertEqual(after.dependents, idle.dependents, event)
    }
  }

  /// ⟲ V1o V11: Claude 2.1.302 named the agent on every `TeammateIdle` and `SubagentStop` (19 and 26 lines). One with
  /// no `agent_id` is still an agent's — an agent CommandOS can't name — never the pane's own and never unknown: the
  /// pane stays at its prompt, and the self-check has nothing to say.
  func testAnAgentOnlyEventWithNoAgentIDIsHarmless() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    for event in ["TeammateIdle", "SubagentStop"] {
      let hook = try hook(try stdin(["hook_event_name": event, "transcript_path": "/private/tmp/t.jsonl"]), event: event)
      XCTAssertNil(hook.agentID)
      XCTAssertTrue(hook.isAgentScoped, event)
      let expected: SubAgentSignal.Event = event == "TeammateIdle" ? .wentIdle : .stopped
      XCTAssertEqual(hook.signal.kind, .subAgent(SubAgentSignal(agentID: SubAgentSignal.unnamedAgent, event: expected)))
      let after = idle.applying(hook.signal)
      XCTAssertEqual(after.state, idle.state, event)
      let check = SignalSelfCheck(provider: .claude, expectsStatusLine: false)
      XCTAssertEqual(check.observing(hook).result, check.result, event)
    }
  }

  /// ⟲ A teammate's `SendMessage` still answers its own permission prompt, as its `PostToolUse` did before (the tool
  /// ran); a `SubagentStop` or `TeammateIdle` ends no prompt — no line that says the agent stopped ever let a write
  /// through before.
  func testAnAgentsStopEndsNoPromptButItsMessageToolDoes() throws {
    let idle = AgentInputStateMachine.claudeAtPrompt()
    let asked = idle.applying(signal(.subAgent(SubAgentSignal(agentID: "a1", event: .permissionRequested(tool: "SendMessage"))), at: 6))
    XCTAssertEqual(asked.state, .awaitingPermission)
    for event: SubAgentSignal.Event in [.wentIdle, .stopped] {
      let after = asked.applying(signal(.subAgent(SubAgentSignal(agentID: "a1", event: event)), at: 7))
      XCTAssertEqual(after.state, .awaitingPermission, "\(event)")
    }
    let sent = asked.applying(signal(.subAgent(SubAgentSignal(agentID: "a1", event: .messageSent(to: "v1o-other"))), at: 7))
    XCTAssertEqual(sent.state, idle.state)
  }
}
