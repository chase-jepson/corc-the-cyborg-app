import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// V1l R1 end to end (Claude Code 2.1.296, `docs/evidence/v1l-claude-owed-rows-2026-10-09.md`): a Stop hook — live,
/// an active `/goal`'s judge — refuses the first `Stop` of a turn, and the SAME turn goes on with the same prompt id
/// to a second `Stop`; `turn_duration` lands only after that one. Read through the pane's real fold, the first `Stop`
/// reaches no consumer: the rotation's capture never takes its reply as the handoff, the rotation's turn count and
/// the message loop see one turn end — the final one, once its `turn_duration` lands.
final class ClaudeStopHookRotationTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static let nonce = "0123456789abcdef"
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  private static func stamp(_ seconds: TimeInterval) -> String {
    at(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  private func hook(_ transcript: URL, _ event: String, at seconds: TimeInterval, _ fields: [String: Any]) throws -> String {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = transcript.path
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-goal", generation: 1,
      at: Self.at(seconds))
    return String(decoding: line, as: UTF8.self)
  }

  private static func record(_ fields: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }

  private static func typed(_ promptID: String, _ text: String, at seconds: TimeInterval) throws -> String {
    try record([
      "type": "user", "promptId": promptID, "promptSource": "typed", "origin": ["kind": "human"], "turnOrigin": "human",
      "timestamp": stamp(seconds), "message": ["role": "user", "content": text],
    ])
  }

  /// The goal's block, as V1l's live record has it: `isMeta`, the turn's prompt id, "Stop hook feedback:".
  private static func feedback(_ promptID: String, at seconds: TimeInterval) throws -> String {
    try record([
      "type": "user", "isMeta": true, "promptId": promptID, "timestamp": stamp(seconds),
      "message": ["role": "user", "content": "Stop hook feedback:\n[the handoff is written]: not met yet"],
    ])
  }

  private static func turnDuration(at seconds: TimeInterval) throws -> String {
    try record(["type": "system", "subtype": "turn_duration", "isMeta": false, "timestamp": stamp(seconds)])
  }

  private func append(_ text: String, to file: URL) throws {
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
  }

  /// ⟲ The handoff request's turn, refused at its first `Stop` by a Stop hook and kept going to a second one: until
  /// the turn's `turn_duration`, the capture finds no end, no turn is counted, no drain ends a turn for the message
  /// loop. Then the turn's FINAL reply is the one end — never the first `Stop`'s.
  func testARequestTurnAStopHookKeptGoingIsCapturedAtItsFinalEnd() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-goal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let spool = folder.appendingPathComponent("signals.jsonl")
    let transcript = folder.appendingPathComponent("transcript.jsonl")
    try Data(
      [
        try hook(transcript, "SessionStart", at: 1, ["source": "startup"]),
        try hook(transcript, "UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"]),
        try hook(transcript, "Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "hello"]),
        try hook(transcript, "UserPromptSubmit", at: 10, ["prompt_id": "req", "prompt": "Corc rotation \(Self.nonce): hand off"]),
      ].joined().utf8
    ).write(to: spool)
    try Data((try Self.typed("p0", "hi", at: 1.99) + Self.turnDuration(at: 3.08) + Self.typed("req", "hand off", at: 9.99)).utf8)
      .write(to: transcript)
    var signals = AgentPaneSignals(
      .init(
        agent: "agent-goal", generation: 1, subscription: .claudePersonal, spoolPath: spool.path, launchedAt: Self.t0,
        launchVersion: "2.1.296", expectsStatusLine: false))
    signals = signals.notingAutomationWrite(at: Self.at(9.9))
    let start = signals.draining(now: Self.at(10.1))
    signals = start.signals
    var events = start.events
    var fold = RotationPaneFold(provider: .claude).applying(events, lastPromptInputAt: nil).fold
    let drain = { (seconds: TimeInterval) -> [PaneSignalEvent] in
      let step = signals.draining(now: Self.at(seconds))
      signals = step.signals
      fold = fold.applying(step.events, lastPromptInputAt: nil).fold
      events += step.events
      return step.events
    }

    try append(try hook(transcript, "Stop", at: 12, ["prompt_id": "req", "last_assistant_message": "first reply", "stop_hook_active": false]), to: spool)
    XCTAssertFalse(MessagingEvidence.endsATurn(drain(12.1)))
    XCTAssertNil(RotationTurnHistory().adding(events).end(of: .promptHolding(Self.nonce)), "the first Stop is no end yet")
    try append(try Self.feedback("req", at: 13.5), to: transcript)
    XCTAssertFalse(MessagingEvidence.endsATurn(drain(13.6)))
    try append(try hook(transcript, "PreToolUse", at: 18.5, ["prompt_id": "req", "tool_name": "Bash"]), to: spool)
    XCTAssertFalse(MessagingEvidence.endsATurn(drain(22.1)), "refused: no end, ten seconds after it or not")
    XCTAssertNil(RotationTurnHistory().adding(events).end(of: .promptHolding(Self.nonce)))
    XCTAssertEqual(fold.work(now: Self.at(22.1)).turns, 1, "only the earlier turn is over")

    try append(try hook(transcript, "Stop", at: 23, ["prompt_id": "req", "last_assistant_message": "final reply", "stop_hook_active": true]), to: spool)
    XCTAssertFalse(MessagingEvidence.endsATurn(drain(23.05)))
    try append(try Self.turnDuration(at: 23.08), to: transcript)
    XCTAssertTrue(MessagingEvidence.endsATurn(drain(23.2)))
    XCTAssertEqual(RotationTurnHistory().adding(events).end(of: .promptHolding(Self.nonce)), .finished("final reply"))
    XCTAssertEqual(fold.work(now: Self.at(23.2)).turns, 2)
  }
}
