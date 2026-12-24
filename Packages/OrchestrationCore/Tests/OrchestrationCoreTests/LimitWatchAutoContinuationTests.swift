import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// V1j delta 3 (Claude Code 2.1.296, `docs/evidence/v1j-claude-self-started-2026-10-09.md` C2): Claude's quota
/// auto-resume starts a turn with a plain prompt — "Your claude.ai usage limit has reset. Continue the task …"
/// — that looks typed. Its transcript record says Claude started it (`origin.kind` "auto-continuation",
/// `turnOrigin` "auto_continuation"; binary only, live OWED). Read through the pane's real fold: no resume at
/// its unproven start, even when the owner pressed Enter just before it (the prompt never takes that Enter);
/// a resume at its clean end; the same wait when it fails on the limit (lane-cl2's rule, review-flag1 OOS-1).
final class LimitWatchAutoContinuationTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private static let autoResumeText =
    "Your claude.ai usage limit has reset. Continue the task you were working on when the limit was reached; do not repeat work that is already complete."
  private var folders: [URL] = []

  override func tearDown() {
    folders.forEach { try? FileManager.default.removeItem(at: $0) }
    folders = []
    super.tearDown()
  }

  private struct Pane {
    let spool: URL
    let transcript: URL
    var signals: AgentPaneSignals
  }

  private static func stamp(_ date: Date) -> String {
    date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  private func append(_ text: String, to file: URL) throws {
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
  }

  private func hook(_ pane: Pane, _ event: String, at date: Date, _ fields: [String: Any]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    stdin["transcript_path"] = pane.transcript.path
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-auto", generation: 1, at: date)
    try append(String(decoding: line, as: UTF8.self), to: pane.spool)
    // Claude writes `turn_duration` after a turn's final `Stop`: the word that the turn ended (V1l R1).
    if event == "Stop" {
      try record(pane, ["type": "system", "subtype": "turn_duration", "isMeta": false, "timestamp": Self.stamp(date)])
    }
  }

  private func record(_ pane: Pane, _ record: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    try append(String(decoding: data, as: UTF8.self) + "\n", to: pane.transcript)
  }

  /// A pane that ran one turn, then hit its 5-hour limit at `hitAt`: the `StopFailure` and the transcript's
  /// limit record with its reset time. The watch waits.
  private func limitedPane(_ harness: Harness) throws -> Pane {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-auto-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    folders.append(folder)
    let start = Harness.hitAt.addingTimeInterval(-60)
    var pane = Pane(
      spool: folder.appendingPathComponent("signals.jsonl"), transcript: folder.appendingPathComponent("transcript.jsonl"),
      signals: AgentPaneSignals(
        .init(
          agent: "agent-auto", generation: 1, subscription: .claudePersonal,
          spoolPath: folder.appendingPathComponent("signals.jsonl").path, launchedAt: start, launchVersion: "2.1.296",
          expectsStatusLine: false)))
    try hook(pane, "SessionStart", at: start.addingTimeInterval(1), ["source": "startup"])
    try hook(pane, "UserPromptSubmit", at: start.addingTimeInterval(10), ["prompt_id": "p1", "prompt": "first"])
    try hook(pane, "Stop", at: start.addingTimeInterval(15), ["prompt_id": "p1", "last_assistant_message": "ok"])
    try hook(pane, "UserPromptSubmit", at: Harness.hitAt.addingTimeInterval(-5), ["prompt_id": "p2", "prompt": "second"])
    try hook(pane, "StopFailure", at: Harness.hitAt, ["prompt_id": "p2", "error": "rate_limit"])
    try record(pane, [
      "type": "assistant", "isApiErrorMessage": true, "error": "rate_limit", "apiError": "usage_limit_reached",
      "apiErrorParams": ["rate_limit_info": ["resetsAt": Harness.resetAt.timeIntervalSince1970, "rateLimitType": "five_hour"]],
      "timestamp": Self.stamp(Harness.hitAt.addingTimeInterval(0.2)),
      "message": ["role": "assistant", "content": [["type": "text", "text": "You've hit your session limit"]]],
    ])
    let step = pane.signals.draining(now: Harness.hitAt.addingTimeInterval(0.5))
    pane.signals = step.signals
    harness.drained(step, at: Harness.hitAt.addingTimeInterval(0.5))
    XCTAssertTrue(harness.watch.isWaiting)
    return pane
  }

  /// After the reset: the owner types `/cost` and presses Enter (no prompt goes in); 1.2 s later Claude's
  /// auto-resume fires, and its record lands 0.1 s after its hook.
  private func autoResumes(_ pane: inout Pane, _ harness: Harness) throws {
    let fire = Harness.resetAt.addingTimeInterval(60)
    harness.tick(at: fire.addingTimeInterval(-2))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: false, at: fire.addingTimeInterval(-1.5))
    pane.signals = pane.signals.recordingUserInput(isSubmitKey: true, at: fire.addingTimeInterval(-1.2))
    try hook(pane, "UserPromptSubmit", at: fire, ["prompt_id": "p-auto", "prompt": Self.autoResumeText])
    let line = pane.signals.draining(now: fire.addingTimeInterval(0.05))
    pane.signals = line.signals
    harness.drained(line, at: fire.addingTimeInterval(0.05))
    XCTAssertTrue(harness.watch.isWaiting, "no resume at an unproven start")
    try record(pane, [
      "type": "user", "promptId": "p-auto", "promptSource": "system", "origin": ["kind": "auto-continuation"],
      "turnOrigin": "auto_continuation", "timestamp": Self.stamp(fire.addingTimeInterval(-0.02)),
      "message": ["role": "user", "content": Self.autoResumeText],
    ])
    let recorded = pane.signals.draining(now: fire.addingTimeInterval(0.15))
    pane.signals = recorded.signals
    harness.drained(recorded, at: fire.addingTimeInterval(0.15))
    XCTAssertTrue(harness.watch.isWaiting, "its record says Claude started it")
    XCTAssertEqual(pane.signals.machine.turnSettle(now: fire.addingTimeInterval(0.15)), .backgroundTaskTurnRunning)
    XCTAssertFalse(
      (line.events + recorded.events).contains { event in
        if case .prompt(let prompt) = event { prompt.isOwnerProven } else { false }
      }, "the owner's /cost Enter never went with it")
  }

  /// ⟲ The auto-continuation is no resume at its start; its clean end is: one "continued", the banner goes.
  func testAnAutoContinuationResumesOnlyAtItsCleanEnd() throws {
    let harness = Harness()
    var pane = try limitedPane(harness)
    try autoResumes(&pane, harness)
    XCTAssertEqual(harness.notices.filter { $0.kind == .continued }, [])
    let end = Harness.resetAt.addingTimeInterval(90)
    try hook(pane, "Stop", at: end, ["prompt_id": "p-auto", "last_assistant_message": "done"])
    harness.drained(pane.signals.draining(now: end.addingTimeInterval(0.1)), at: end.addingTimeInterval(0.1))
    XCTAssertFalse(harness.watch.isWaiting)
    XCTAssertNil(harness.banner)
    XCTAssertEqual(
      harness.notices.filter { $0.kind == .continued }.map(\.body), ["claude·personal·opus 2 continued at 3:11 PM."])
  }

  /// ⟲ The auto-continuation fails on the limit: the same wait goes on, with no second limit notice.
  func testAnAutoContinuationThatFailsOnTheLimitKeepsTheWait() throws {
    let harness = Harness()
    var pane = try limitedPane(harness)
    let waiting = harness.banner
    try autoResumes(&pane, harness)
    let end = Harness.resetAt.addingTimeInterval(61)
    try hook(pane, "StopFailure", at: end, ["prompt_id": "p-auto", "error": "rate_limit"])
    harness.drained(pane.signals.draining(now: end.addingTimeInterval(0.1)), at: end.addingTimeInterval(0.1))
    XCTAssertTrue(harness.watch.isWaiting)
    XCTAssertEqual(harness.notices.filter { $0.kind == .limitHit }.count, 1)
    XCTAssertEqual(harness.notices.filter { $0.kind == .continued }, [])
    XCTAssertNotNil(waiting)
  }
}
