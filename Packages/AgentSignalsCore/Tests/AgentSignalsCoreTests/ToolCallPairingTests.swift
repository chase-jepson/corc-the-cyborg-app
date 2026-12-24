import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-mark9 item 1 (review-mark3 F1): Claude's `PreToolUse` and `PostToolUse` pair by their `tool_use_id`, through the helper's spool line, the reader and the machine, so a call
/// with no `PostToolUse` (a hook or the owner denied it, it failed, its line was lost) never closes on another call's end, and runs on to its turn's end. Every line here is made by
/// the helper's own projection, with its helper's birth (`born`) and its write time (`at`), and read back by the App's reader.
final class ToolCallPairingTests: XCTestCase {
  private let base: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: base + seconds) }

  /// One line as the helper writes it for `stdin`: its helper born at `seconds`, the line written 50 ms later.
  private func line(_ stdin: [String: Any], at seconds: Double) throws -> Data {
    var fields: [String: Any] = ["session_id": "s", "transcript_path": "/private/tmp/t.jsonl"]
    fields.merge(stdin) { $1 }
    let event = fields["hook_event_name"] as? String ?? ""
    return ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: fields), event: event, agent: "agent-1", generation: 1, at: at(seconds + 0.05), born: at(seconds))
  }

  private func hook(_ data: Data, at seconds: Double) throws -> ClaudeHookEvent {
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let hook) = reader.read(line: data.dropLast(), now: at(seconds + 0.1)) else {
      throw XCTSkip("not a hook line: \(String(decoding: data, as: UTF8.self))")
    }
    return hook
  }

  private func hook(_ stdin: [String: Any], at seconds: Double) throws -> ClaudeHookEvent {
    try hook(try line(stdin, at: seconds), at: seconds)
  }

  private func pre(_ tool: String, _ id: String?, agent: String? = nil) -> [String: Any] {
    var stdin: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": ["command": "x"]]
    if let id { stdin["tool_use_id"] = id }
    if let agent { stdin["agent_id"] = agent }
    return stdin
  }

  private func post(_ tool: String, _ id: String?, agent: String? = nil) -> [String: Any] {
    var stdin = pre(tool, id, agent: agent)
    stdin["hook_event_name"] = "PostToolUse"
    return stdin
  }

  /// The machine after `lines`, each applied as the App's signals service applies it: its hook run noted, then its signal.
  private func machine(_ lines: [(stdin: [String: Any], seconds: Double)]) throws -> AgentInputStateMachine {
    try lines.reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { machine, line in
      let event = try hook(line.stdin, at: line.seconds)
      return machine.notingHookRun(event).applying(event.signal)
    }
  }

  private let prompt: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "fix it"]
  private let stop: [String: Any] = ["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Done.", "background_tasks": []]

  // MARK: The line

  /// ⟲ Mutants "the projection drops the id" and "the reader drops it": a `PreToolUse` and a `PostToolUse` keep their `tool_use_id` on the spool line, the reader reads it, and the
  /// signal carries it. Any other line carries none. A line an older helper wrote, with no id, still reads as the same tool call, with none.
  func testAToolLineKeepsItsCallsIDAndAnOldLineStillReads() throws {
    let started = try hook(pre("Bash", "toolu_FAKE00000000000000000001"), at: 10)
    XCTAssertEqual(started.toolUseID, "toolu_FAKE00000000000000000001")
    XCTAssertEqual(started.signal.toolUseID, "toolu_FAKE00000000000000000001")
    XCTAssertEqual(started.signal.kind, .toolStarted(name: "Bash"))
    XCTAssertEqual(started.missingFields, [])
    XCTAssertEqual(try hook(post("Bash", "toolu_FAKE00000000000000000001"), at: 11).signal.toolUseID, "toolu_FAKE00000000000000000001")
    XCTAssertNil(try hook(stop, at: 12).signal.toolUseID)

    let old = Data(#"{"agent":"agent-1","at":1000010.05,"event":"PreToolUse","gen":1,"session_id":"s","src":"hook","tool_name":"Bash","v":1}"#.utf8)
    let read = try hook(old + Data("\n".utf8), at: 10)
    XCTAssertEqual(read.kind, .preToolUse(tool: "Bash"))
    XCTAssertNil(read.toolUseID)
    XCTAssertNil(read.signal.toolUseID)
  }

  /// ⟲ lane-mark10 item 5, mutant "the id is in the field list": a `PreToolUse` and `PostToolUse` whose stdin has no `tool_use_id` is no self-check finding. A Claude that stopped
  /// sending it would otherwise hold every write on its pane: messages, Continue, everything. Pairing by id is an improvement, not a safety need: the pair still pairs, by count, and
  /// the check keeps one note of it, once. A pair with its ids leaves none.
  func testAPairWithNoIDIsNoFindingAndStillPairs() throws {
    var check = SignalSelfCheck(provider: .claude)
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    for (stdin, seconds) in [(prompt, 10.0), (pre("Bash", nil), 20), (post("Bash", nil), 21), (pre("Read", nil), 22), (post("Read", nil), 23), (stop, 40)] {
      let read = try hook(stdin, at: seconds)
      XCTAssertEqual(read.missingFields, [], "\(stdin)")
      check = check.observing(read)
      machine = machine.notingHookRun(read).applying(read.signal)
    }
    if case .failed(let findings) = check.result { XCTFail("a finding: \(findings)") }
    XCTAssertEqual(check.notes, [SignalSelfCheck.noToolUseIDNote])
    XCTAssertEqual(
      machine.turnWindows.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(20), end: at(21)), AgentTurnWindows.ToolCall(start: at(22), end: at(23))])

    let paired = try [pre("Bash", "toolu_FAKE00000000000000000003"), post("Bash", "toolu_FAKE00000000000000000003")].reduce(SignalSelfCheck(provider: .claude)) {
      $0.observing(try hook($1, at: 30))
    }
    XCTAssertEqual(paired.notes, [])
  }

  /// ⟲ Mutant "the bare line drops the id": a line too long for the cap whatever is trimmed keeps the call's id with its tool's name, so its two lines still pair.
  func testABareLineKeepsTheCallsID() throws {
    let long = String(repeating: "\u{1}", count: 256)
    var stdin = pre("Bash", "toolu_FAKE00000000000000000002")
    stdin["session_id"] = long
    stdin["prompt_id"] = long
    let data = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin.merging(["transcript_path": "/private/tmp/t.jsonl"]) { $1 }), event: "PreToolUse", agent: long,
      generation: 1, at: at(10.05), born: at(10))
    let text = String(decoding: data, as: UTF8.self)
    XCTAssertLessThanOrEqual(data.count, SignalSpool.maxLineBytes + 1)
    XCTAssertTrue(text.contains(#""trimmed":true"#), text)
    XCTAssertFalse(text.contains("session_id"), "not the bare line: \(text)")
    XCTAssertTrue(text.contains(#""tool_use_id":"toolu_FAKE00000000000000000002""#), text)
  }

  // MARK: The machine

  /// ⟲ Mutants "Claude pairs by count" and "an end of another call ends one": a turn with a `Write` the owner's hook denied at 12 (its `PreToolUse`, never a `PostToolUse`), a
  /// `Bash` from 30 to 31, then a `PostToolUse` of a call that never started here (its `PreToolUse` lost), and `Stop` at 40. The Bash's end and the stray end leave the Write running,
  /// so the turn keeps one call, from 12 to its end less the margin. Counted, the stray end would have closed it at 32, and a job born at 35 would be in no call.
  func testTheMachinePairsClaudesCallsByTheirIDs() throws {
    let turns = try machine([
      (prompt, 10), (pre("Write", "toolu_W"), 12), (pre("Bash", "toolu_B"), 30), (post("Bash", "toolu_B"), 31), (post("Read", "toolu_LOST"), 32), (stop, 40),
    ]).turnWindows

    XCTAssertEqual(turns.windows, [
      AgentTurnWindows.Window(start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(12), end: at(40 - AgentTurnWindows.toolCallEndMargin))], isEndBorn: true),
    ])
    XCTAssertEqual(turns.place(at(35), reach: AgentTurnWindows.claudeHookReach), .toolCall)
  }

  /// ⟲ Lines with no id (an older helper's) pair by count among themselves, as before: two calls side by side make one stretch, to the end that left none running.
  func testLinesWithNoIDPairByCount() throws {
    let turns = try machine([(prompt, 10), (pre("Bash", nil), 12), (pre("Read", nil), 13), (post("Read", nil), 14), (post("Bash", nil), 15), (stop, 40)]).turnWindows

    XCTAssertEqual(turns.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(12), end: at(15))])
  }

  /// ⟲ Mutants "an agent pairs by count" and "an agent's stretch runs to its stop": a sub-agent's denied call, its next call, and an end of a call that never started (its start line
  /// lost) pair by their ids: the denied call runs on. Its `SubagentStop` keeps the stretch that still runs up to the margin before the stop: the owner's SubagentStop hooks, born
  /// with Corc's, are never inside its call.
  func testAnAgentsCallsPairByIDAndStopShortOfItsStop() throws {
    let subagentStop: [String: Any] = ["hook_event_name": "SubagentStop", "agent_id": "sub-1", "agent_type": "general-purpose", "stop_hook_active": false]
    let turns = try machine([
      (prompt, 10), (pre("Write", "toolu_SW", agent: "sub-1"), 12), (pre("Bash", "toolu_SB", agent: "sub-1"), 20), (post("Bash", "toolu_SB", agent: "sub-1"), 21),
      (post("Read", "toolu_SLOST", agent: "sub-1"), 22), (subagentStop, 30),
    ]).turnWindows

    XCTAssertEqual(turns.agentToolCalls, [
      AgentTurnWindows.AgentToolCall(agent: "sub-1", call: AgentTurnWindows.ToolCall(start: at(12), end: at(30 - AgentTurnWindows.toolCallEndMargin))),
    ])
    XCTAssertEqual(turns.place(at(29.98), reach: AgentTurnWindows.claudeHookReach), .hook, "the owner's SubagentStop hook")
    XCTAssertEqual(turns.place(at(25), reach: AgentTurnWindows.claudeHookReach), .toolCall, "the sub-agent's job, inside its running call")
  }
}
