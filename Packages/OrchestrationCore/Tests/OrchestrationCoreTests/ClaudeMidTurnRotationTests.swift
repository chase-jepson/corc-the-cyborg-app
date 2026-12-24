import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// V1j delta 2 end to end (Claude Code 2.1.295 and 2.1.296, `docs/evidence/v1j-claude-self-started-2026-10-09.md`):
/// a turn has ONE prompt id. A `UserPromptSubmit` that comes while the handoff request's turn runs — a
/// background task's notification, or the owner's prompt typed while busy (V1i N(b)) — carries the
/// request's own id, and so does that turn's one `Stop`, whose reply may answer the prompt folded in. Read
/// through the pane's real fold, the `Stop` is never the handoff (the transcript's turn decides), and A9
/// hears what came.
final class ClaudeMidTurnRotationTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static let nonce = "0123456789abcdef"
  private static let notification =
    "<task-notification>\n<task-id>taskFAKE1</task-id>\n<tool-use-id>toolu_FAKE1</tool-use-id>\n<status>completed</status>\n<summary>Background command \"Run v1j background probe echo after 2s sleep\" completed (exit code 0)</summary>\n</task-notification>"
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private func hook(_ event: String, at seconds: TimeInterval, _ fields: [String: Any]) throws -> String {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = "/private/tmp/claude-mid-turn-transcript-none.jsonl"
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-mid", generation: 1,
      at: Self.t0.addingTimeInterval(seconds))
    return String(decoding: line, as: UTF8.self)
  }

  /// The handoff request's turn as the predecessor's pane reads it: the request (CommandOS's own write,
  /// "req"), `midTurn` — a `UserPromptSubmit` with the request's own id while it runs — then its `Stop`.
  private func requestTurn(midTurn prompt: String, ownerKeys: Bool) throws -> (events: [PaneSignalEvent], activity: [AgentActivity]) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-mid-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let spool = folder.appendingPathComponent("signals.jsonl")
    let lines = [
      try hook("SessionStart", at: 1, ["source": "startup"]),
      try hook("UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"]),
      try hook("Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "hello"]),
      try hook("UserPromptSubmit", at: 10, ["prompt_id": "req", "prompt": "Corc rotation \(Self.nonce): hand off"]),
    ]
    try Data(lines.joined().utf8).write(to: spool)
    var signals = AgentPaneSignals(
      .init(
        agent: "agent-mid", generation: 1, subscription: .claudePersonal, spoolPath: spool.path, launchedAt: Self.t0,
        launchVersion: "2.1.295", expectsStatusLine: false))
    signals = signals.notingAutomationWrite(at: Self.t0.addingTimeInterval(9.9))
    let start = signals.draining(now: Self.t0.addingTimeInterval(11))
    signals = start.signals
    var fold = RotationPaneFold(provider: .claude).applying(start.events, lastPromptInputAt: nil).fold
    if ownerKeys {
      signals = signals.recordingUserInput(isSubmitKey: false, at: Self.t0.addingTimeInterval(14.5))
      signals = signals.recordingUserInput(isSubmitKey: true, at: Self.t0.addingTimeInterval(14.975))
    }
    let handle = try FileHandle(forWritingTo: spool)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(try hook("UserPromptSubmit", at: 15, ["prompt_id": "req", "prompt": prompt]).utf8))
    try handle.write(contentsOf: Data(try hook("Stop", at: 17, ["prompt_id": "req", "last_assistant_message": "task done"]).utf8))
    try handle.close()
    let rest = signals.draining(now: Self.t0.addingTimeInterval(18))
    let step = fold.applying(rest.events, lastPromptInputAt: rest.signals.machine.lastPromptInputAt)
    fold = step.fold
    return (start.events + rest.events, step.activity)
  }

  /// ⟲ A background task's notification folded into the request's turn: A9 hears a turn Claude started on its
  /// own, and the request's `Stop` — "task done", whole — is not the handoff.
  func testAMidTurnNotificationIsNeverTheHandoff() throws {
    let turn = try requestTurn(midTurn: Self.notification, ownerKeys: false)
    XCTAssertTrue(turn.activity.contains(.backgroundTaskTurnStarted), "\(turn.activity)")
    XCTAssertNil(RotationTurnHistory().adding(turn.events).end(of: .promptHolding(Self.nonce)))
  }

  /// ⟲ The owner's prompt typed while the request's turn runs: A9 hears the owner, and the `Stop` is not the
  /// handoff.
  func testAMidTurnOwnerPromptIsNeverTheHandoff() throws {
    let turn = try requestTurn(midTurn: "what next?", ownerKeys: true)
    XCTAssertTrue(turn.activity.contains(.userInput), "\(turn.activity)")
    XCTAssertNil(RotationTurnHistory().adding(turn.events).end(of: .promptHolding(Self.nonce)))
  }
}
