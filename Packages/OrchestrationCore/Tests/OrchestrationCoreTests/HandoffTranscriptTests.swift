import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #8 (fold B): the transcript side of the CommandOS-built handoff, and Show Handoff's
/// newest saved handoff.
final class HandoffTranscriptTests: XCTestCase {
  private var file: URL!

  override func setUpWithError() throws {
    file = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f3-transcript-\(UUID().uuidString).jsonl")
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: file)
  }

  /// ⟲ Prompts and replies come through; a tool result stays a tool result (the builder drops it), and
  /// "Prompt is too long" is an API-error record, never a real reply.
  func testAClaudeTranscriptReadsAsEntries() throws {
    try write([
      user("Build the parser"),
      toolResult(),
      assistant("Done with step one."),
      apiError("Prompt is too long"),
    ])

    let entries = try HandoffTranscript.entries(path: file.path, provider: .claude)

    XCTAssertEqual(entries.map(\.kind), [.userPrompt, .toolResult, .assistantReply, .assistantReply])
    XCTAssertEqual(entries[0].text, "Build the parser")
    XCTAssertEqual(entries[2].text, "Done with step one.")
    XCTAssertFalse(entries[2].isAPIErrorMessage)
    XCTAssertTrue(entries[3].isAPIErrorMessage)
  }

  /// ⟲ review-cl1b LOW-i: a prompt folded into a running turn (V1i N(b), a `queued_command` record) is the
  /// owner's request only when a person typed it. A background task's notification folded in the same way
  /// is the CLI's own context — never the owner's words in a built handoff — and so is one whose origin is
  /// unknown.
  func testAFoldedInPromptIsTheOwnersOnlyWhenAPersonTypedIt() throws {
    func entry(_ origin: String) throws -> TranscriptEntry? {
      let line = #"{"type": "attachment", "attachment": {"type": "queued_command", "prompt": "the text", "#
        + origin + #"}}"#
      return HandoffTranscript.claudeEntry(ClaudeTranscriptParser.parse(line: Data(line.utf8)))
    }
    XCTAssertEqual(try entry(#""commandMode": "prompt", "origin": {"kind": "human"}"#), TranscriptEntry(kind: .userPrompt, text: "the text"))
    XCTAssertEqual(
      try entry(#""commandMode": "task-notification", "origin": {"kind": "task-notification"}"#)?.kind, .environment)
    XCTAssertEqual(try entry(#""commandMode": "task-notification""#)?.kind, .environment)
    XCTAssertEqual(try entry(#""commandMode": "prompt""#)?.kind, .environment)
  }

  // Real user records (fake ids): V1j's live typed prompt and cron fire, lane-cl3c's live slash-command fire
  // and typed command (`cl3c-slash-fires-2.1.296.jsonl`), V1h's background-task notification (its record's
  // `promptSource` and `origin`), and V1j's quota auto-resume (binary reading; live OWED).
  private static let typedRecord =
    #"{"type": "user", "timestamp": "2026-10-09T21:03:18.699Z", "promptId": "00000000-0000-4000-8000-000000003003", "promptSource": "typed", "origin": {"kind": "human"}, "turnOrigin": "human", "version": "2.1.296", "message": {"role": "user", "content": "v1j probe. Reply with exactly: armed."}}"#
  private static let cronRecord =
    #"{"type": "user", "timestamp": "2026-10-09T21:04:24.587Z", "promptId": "00000000-0000-4000-8000-000000003010", "promptSource": "system", "isMeta": true, "turnOrigin": "scheduled", "scheduledTaskId": "cronFAKE1", "scheduledFireId": "00000000-0000-4000-8000-000000003007", "queuePriority": "later", "queueSkipAttachments": true, "version": "2.1.296", "message": {"role": "user", "content": "v1j cron fired. Reply with exactly: cron-ok"}}"#
  private static let slashFireRecord =
    #"{"type": "user", "timestamp": "2026-10-09T22:41:00.475Z", "promptId": "00000000-0000-4000-8000-000000005002", "scheduledTaskId": "00000000", "scheduledFireId": "00000000-0000-4000-8000-000000005105", "turnOrigin": "scheduled", "queuePriority": "later", "queueSkipAttachments": true, "version": "2.1.296", "message": {"role": "user", "content": "<command-message>cl3c-probe</command-message>\n<command-name>/cl3c-probe</command-name>\n<command-args>from-cron</command-args>"}}"#
  private static let notificationRecord =
    #"{"type": "user", "timestamp": "2026-10-08T21:00:21.070Z", "promptId": "00000000-0000-4000-8000-000000000004", "promptSource": "system", "origin": {"kind": "task-notification", "producer": "session-task", "runId": "run-FAKE"}, "version": "2.1.295", "message": {"role": "user", "content": "<task-notification>\n<task-id>taskFAKE1</task-id>\n<tool-use-id>toolu_FAKE01</tool-use-id>\n<status>completed</status>\n<summary>Background command \"sleep 3\" completed (exit code 0)</summary>\n</task-notification>"}}"#
  private static let autoResumeRecord =
    #"{"type": "user", "timestamp": "2026-10-09T21:10:00.000Z", "promptId": "00000000-0000-4000-8000-000000004002", "promptSource": "system", "origin": {"kind": "auto-continuation"}, "turnOrigin": "auto_continuation", "version": "2.1.296", "message": {"role": "user", "content": "Your claude.ai usage limit has reset. Continue the task you were working on when the limit was reached; do not repeat work that is already complete."}}"#
  /// A teammate's idle notice to the lead (V1o, Claude 2.1.302): no `turnOrigin`, `origin` or `promptSource`.
  private static let idleNoticeRecord =
    #"{"type": "user", "timestamp": "2026-10-18T19:49:49.678Z", "promptId": "00000000-0000-4000-8000-000000009002", "version": "2.1.302", "message": {"role": "user", "content": "Another Claude session sent a message:\n<teammate-message teammate_id=\"v1o-mate\" color=\"blue\">\n{\"type\":\"idle_notification\"}\n</teammate-message>"}}"#
  private static let typedCommandRecord =
    #"{"type": "user", "timestamp": "2026-10-09T22:40:08.654Z", "promptId": "00000000-0000-4000-8000-000000005001", "origin": {"kind": "human"}, "turnOrigin": "human", "version": "2.1.296", "message": {"role": "user", "content": "<command-message>cl3c-probe</command-message>\n<command-name>/cl3c-probe</command-name>\n<command-args>typed</command-args>"}}"#

  private static func claudeEntry(_ line: String) -> TranscriptEntry? {
    HandoffTranscript.claudeEntry(ClaudeTranscriptParser.parse(line: Data(line.utf8)))
  }

  /// ⟲ lane-cl3c (review-cl3b OOS-a): a prompt Claude started itself — a cron fire, a slash-command fire, a
  /// background task's notification, a quota auto-resume — is the CLI's own context in a built handoff, never
  /// the owner's request: the handoff goes into the successor's kickoff, read as the owner's words. Only a
  /// person's prompt is a request; a person's slash command's own record is no entry (its text is no request).
  func testOnlyAPromptAPersonStartedIsARequest() {
    XCTAssertEqual(Self.claudeEntry(Self.typedRecord)?.kind, .userPrompt)
    for (name, line) in [
      ("cron", Self.cronRecord), ("slash fire", Self.slashFireRecord), ("notification", Self.notificationRecord),
      ("auto-resume", Self.autoResumeRecord), ("a teammate's idle notice", Self.idleNoticeRecord),
    ] {
      XCTAssertEqual(Self.claudeEntry(line)?.kind, .environment, name)
    }
    XCTAssertNil(Self.claudeEntry(Self.typedCommandRecord))
  }

  /// ⟲ The same through the built handoff: the owner's prompt is the first request; the turns Claude started
  /// itself are not requests at all — the builder drops `.environment` entries — but their replies are replies.
  func testTheBuiltHandoffHoldsOnlyTheOwnersRequests() throws {
    let records = try [Self.typedRecord, Self.cronRecord, Self.slashFireRecord, Self.notificationRecord, Self.autoResumeRecord]
      .map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    try write([records[0], assistant("armed")] + records.dropFirst().flatMap { [$0, assistant("ok")] })
    let entries = try HandoffTranscript.entries(path: file.path, provider: .claude)

    let handoff = CommandOSHandoffBuilder.build(HandoffBuilderInput(entries: entries, reason: "The context is full"))

    XCTAssertTrue(handoff.contains("First request:\nv1j probe. Reply with exactly: armed."), handoff)
    XCTAssertFalse(handoff.contains("Recent requests"), handoff)
    for text in ["cron fired", "<command-message>", "<task-notification>", "usage limit has reset"] {
      XCTAssertFalse(handoff.contains(text), "\(text) in \(handoff)")
    }
  }

  /// A long file: its first prompt and its newest turns, never a line cut at an edge.
  func testALongFileKeepsItsHeadAndTail() throws {
    let filler = (0..<200).map { assistant("filler \($0) " + String(repeating: "y", count: 200)) }
    try write([user("The first goal")] + filler + [user("The last ask"), assistant("The last reply")])

    let entries = try HandoffTranscript.entries(path: file.path, provider: .claude, headBytes: 600, tailBytes: 900)

    XCTAssertEqual(entries.first?.text, "The first goal")
    XCTAssertEqual(entries.suffix(2).map(\.text), ["The last ask", "The last reply"])
    XCTAssertLessThan(entries.count, 20)
  }

  func testTheBuilderTakesTheEntries() throws {
    try write([user("Build the parser"), assistant("Step one is done.")])
    let entries = try HandoffTranscript.entries(path: file.path, provider: .claude)

    let handoff = CommandOSHandoffBuilder.build(HandoffBuilderInput(entries: entries, reason: "The context is full"))

    XCTAssertTrue(handoff.contains("Build the parser"), handoff)
    XCTAssertTrue(handoff.contains("Step one is done."), handoff)
  }

  func testTheNewestHandoffIsShownNeverAKickoff() {
    let names = ["2-20261007T120000.000Z.md", "10-20261007T110000.000Z.md", "11-20261007T130000.000Z-kickoff.md", "notes.txt"]

    XCTAssertEqual(HandoffFiles.latestHandoff(in: names), "10-20261007T110000.000Z.md")
    XCTAssertNil(HandoffFiles.latestHandoff(in: ["3-x-kickoff.md"]))
  }

  // MARK: Helpers

  private func write(_ records: [[String: Any]]) throws {
    let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
    try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
  }

  private let stamp = "2026-10-07T12:00:00.000Z"

  private func user(_ text: String) -> [String: Any] {
    ["type": "user", "isSidechain": false, "promptId": UUID().uuidString.lowercased().prefix(8).description,
     "timestamp": stamp, "message": ["role": "user", "content": text]]
  }

  private func toolResult() -> [String: Any] {
    ["type": "user", "isSidechain": false, "timestamp": stamp,
     "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]]]
  }

  private func assistant(_ text: String) -> [String: Any] {
    ["type": "assistant", "isSidechain": false, "timestamp": stamp,
     "message": ["id": "m", "content": [["type": "text", "text": text]]]]
  }

  private func apiError(_ text: String) -> [String: Any] {
    ["type": "assistant", "isSidechain": false, "isApiErrorMessage": true, "error": "invalid_request", "timestamp": stamp,
     "message": ["id": "e", "model": "<synthetic>", "content": [["type": "text", "text": text]]]]
  }
}
