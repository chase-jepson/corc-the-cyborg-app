import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-mark7 item 2 on Codex: the rollout writes no command begin or end records, but the model's call and its output, each with its own time and the call's id. A command the
/// call runs is born between them. Replayed from CX1's 0.164 capture (zero spend): session A's turn T3 ran `exec` from its `custom_tool_call` at 06:55:06.509 to its
/// `custom_tool_call_output` at 06:55:15.960, 8 ms before `task_complete`.
final class CodexToolCallWindowTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private static func date(_ text: String) throws -> Date { try XCTUnwrap(SignalTime.isoDate(text)) }

  /// ⟲ Mutant "no tool-call edge": each call and output record says its edge, by its call id, and keeps the record it was before. A `spawn_agent` call is a sub-agent's thread and a
  /// call too. Other records say none.
  func testCallAndOutputRecordsSayTheirEdges() throws {
    let lines = try Cx1Fixture.records(session: "A", turns: ["T3"]).map(CodexRolloutRecordParser.parse(line:))
    let edges = lines.compactMap { line in line.toolCall.map { (line.at, $0) } }
    XCTAssertEqual(edges.map(\.1), [.started(callID: "call_t3"), .ended(callID: "call_t3")])
    XCTAssertEqual(edges.map(\.0), [try Self.date("2026-11-02T06:55:06.509Z"), try Self.date("2026-11-02T06:55:15.960Z")])

    let spawn = Data(#"{"timestamp":"2026-11-02T06:55:01.000Z","type":"response_item","payload":{"type":"function_call","name":"spawn_agent","call_id":"c9"}}"#.utf8)
    let parsed = CodexRolloutRecordParser.parse(line: spawn)
    XCTAssertEqual(parsed.record, .subAgentThread)
    XCTAssertEqual(parsed.toolCall, .started(callID: "c9"))
    for (type, kind) in [("response_item", "local_shell_call"), ("response_item", "function_call_output")] {
      let line = Data(#"{"timestamp":"2026-11-02T06:55:01.000Z","type":"\#(type)","payload":{"type":"\#(kind)","call_id":"c1"}}"#.utf8)
      XCTAssertNotNil(CodexRolloutRecordParser.parse(line: line).toolCall, kind)
    }
    let message = Data(#"{"timestamp":"2026-11-02T06:55:01.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[]}}"#.utf8)
    XCTAssertNil(CodexRolloutRecordParser.parse(line: message).toolCall)
    let event = Data(#"{"timestamp":"2026-11-02T06:55:01.000Z","type":"event_msg","payload":{"type":"function_call","call_id":"c1"}}"#.utf8)
    XCTAssertNil(CodexRolloutRecordParser.parse(line: event).toolCall, "only a response item")
  }

  /// ⟲ Mutant "the pane drops Codex's tool records": session A followed as the App follows a rollout. T3's window holds its `exec` call, by the records' own times, so a command
  /// born in it is the agent's work also in the turn's last 15 s. The turns with no call hold none.
  func testTheRolloutsToolCallIsItsTurnsWindow() throws {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let text = try Cx1Fixture.records(session: "A").map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
    try folder.write("rollout.jsonl", text)
    let end = try XCTUnwrap(CodexRolloutRecordParser.parse(line: try XCTUnwrap(try Cx1Fixture.records(session: "A").last)).at)
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.164.0", expectsStatusLine: false)
    )
    .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(1) }
    .draining(now: end.addingTimeInterval(5)).signals

    let turns = signals.machine.turnWindows
    XCTAssertEqual(turns.provider, .codex)
    let t3 = try XCTUnwrap(turns.windows.first { $0.start == (try? Self.date("2026-11-02T06:55:06.499Z")) }, "\(turns.windows)")
    XCTAssertEqual(t3.end, try Self.date("2026-11-02T06:55:15.968Z"))
    XCTAssertEqual(t3.toolCalls, [AgentTurnWindows.ToolCall(start: try Self.date("2026-11-02T06:55:06.509Z"), end: try Self.date("2026-11-02T06:55:15.960Z"))])
    XCTAssertTrue(turns.isInsideATurn(try Self.date("2026-11-02T06:55:10.000Z"), lag: 15), "the command, 6 s before the end")
    XCTAssertFalse(turns.isInsideATurn(try Self.date("2026-11-02T06:55:06.504Z"), lag: 15), "before the call, in the last 15 s")
    XCTAssertFalse(turns.isInsideATurn(try Self.date("2026-11-02T06:55:15.965Z"), lag: 15), "after the output")
    XCTAssertEqual(turns.windows.filter { !$0.toolCalls.isEmpty }.count, 1, "\(turns.windows)")
  }
}
