import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #4 — `CodexRolloutRecordParser` on C0's rollout shapes and C0b's live records (codex-cli
/// 0.157.1, `codex/c0b-rollout-turns.jsonl`). C0b proved the turn records live (delta 10); compaction,
/// `task_complete.error` and limit records are still provisional.
final class CodexRolloutRecordParserTests: XCTestCase {
  private func parsed(_ path: String) throws -> [CodexRolloutLine] {
    try Fixture.lines(path).map(CodexRolloutRecordParser.parse(line:))
  }

  /// ⟲ Delta 10: the records C0b saw live — `session_meta`, `task_started`, `task_complete` with its
  /// `last_agent_message`, `token_count`, user and assistant messages — are not provisional, and neither
  /// is a token-count reading. Compaction, a failed `task_complete` and a limit report still are, and so
  /// is a reading after a compaction. Before the first turn there is no rollout: "no sample yet".
  func testOnlyTheRecordsNotSeenLiveAreProvisional() throws {
    let live = try parsed("codex/c0b-rollout-turns.jsonl").map(\.record)
    let proven = live.filter {
      switch $0 {
      case .sessionMeta, .turnStarted, .turnCompleted, .tokenCount, .userMessage, .agentMessage: true
      default: false
      }
    }
    XCTAssertEqual(proven.count, 17, "the fixture moved")
    XCTAssertEqual(proven.filter(\.isProvisional), [])
    let synthetic = try parsed("codex/rate-limit-hit.synthetic.jsonl").map(\.record)
    let notProven = synthetic.filter(\.isProvisional)
    XCTAssertEqual(notProven.count, 2, "the limit report and the failed task_complete")
    XCTAssertTrue(CodexRolloutRecord.compacted.isProvisional)

    let fresh = ContextReadingFold(provider: .codex)
    XCTAssertFalse(fresh.reading.caveats.contains(.provisionalParser))
    XCTAssertEqual(fresh.reading.label, .unavailable)
    XCTAssertEqual(fresh.reading.reason, "No sample yet: this session's first turn has not ended.")
    let counted = fresh
      .applying(.codexTokenCount(CodexTokenCount(windowTokens: 258_400, lastTotalTokens: 49_637, rateLimits: nil), at: Clock.at(1)))
    XCTAssertEqual(counted.reading.caveats, [])
    XCTAssertEqual(counted.reading.label, .exact)
    XCTAssertEqual(counted.applying(.codexCompaction(at: Clock.at(2))).reading.caveats, [.provisionalParser])
  }

  /// ⟲ The shapes 0.157.1 adds beside C0's (delta 10) parse and are ignored safely: a top-level
  /// `ordinal`, `item_completed` of every kind, `thread_settings_applied`, `turn_context`,
  /// `token_usage_record` and the code-mode `custom_tool_call` are `.other` with no signal — never
  /// malformed, never a turn end — and `task_complete` with `completed_at`, `duration_ms` and
  /// `time_to_first_token_ms` is a clean turn end with its reply.
  func testTheNewLiveShapesAreIgnoredSafely() throws {
    let lines = try parsed("codex/c0b-rollout-turns.jsonl")
    let others = Set(lines.compactMap { if case .other(let type) = $0.record { type } else { nil } })
    XCTAssertEqual(
      others,
      ["event_msg/item_completed", "event_msg/thread_settings_applied", "turn_context", "token_usage_record", "response_item"])
    for line in lines {
      if case .malformed(let reason) = line.record { XCTFail(reason) }
      if case .other = line.record { XCTAssertNil(line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))) }
    }
    let ends = lines.compactMap { line -> TurnEnd? in
      guard case .turnEnded(let end)? = line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind
      else { return nil }
      return end
    }
    XCTAssertEqual(ends.compactMap(\.replyHead), [
      "Sent `PAPAYA-5512` to claude·peer 7Q2K and acknowledged message `c0b1a2b3c4d5e6f7`.", "SECOND", "DONE",
      "COMMANDOS-READY 7d41c0b5e9", "MANGO-3381",
    ])
  }

  /// ⟲ (review-cx4 S2 and delta) What tells a fork's copy of older history: its first `session_meta`
  /// names the thread it was forked from, and the copy ends at the fork's own `thread_settings_applied`,
  /// whose `thread_id` is the file's own id. The C0b live thread was no fork; its one settings line is
  /// its own.
  func testAForkAndItsSettingsLineAreTold() throws {
    let fork = Data(
      #"{"timestamp":"2026-10-09T10:00:00.000Z","type":"session_meta","payload":{"id":"t2","forked_from_id":"t1","cli_version":"0.161.0"}}"#
        .utf8)
    XCTAssertEqual(
      CodexRolloutRecordParser.parse(line: fork).record, .sessionMeta(cliVersion: "0.161.0", threadID: "t2", forkedFromID: "t1"))
    let raw = try Fixture.lines("codex/c0b-rollout-turns.jsonl")
    let lines = raw.map(CodexRolloutRecordParser.parse(line:))
    guard case .sessionMeta(let version, let threadID?, nil, _) = lines[0].record else { return XCTFail("\(lines[0].record)") }
    XCTAssertEqual(version, "0.157.1")
    let settings = zip(raw, lines).filter { $0.1.record.isThreadSettingsApplied }.map(\.0)
    XCTAssertEqual(settings.map(CodexRolloutRecordParser.threadSettingsOwner(line:)), [threadID])
    XCTAssertFalse(CodexRolloutRecord.other(type: "event_msg/item_completed").isThreadSettingsApplied)
    let unowned = Data(#"{"timestamp":"2026-10-09T10:00:00.000Z","type":"event_msg","payload":{"type":"thread_settings_applied"}}"#.utf8)
    XCTAssertNil(CodexRolloutRecordParser.threadSettingsOwner(line: unowned))
    XCTAssertNil(CodexRolloutRecordParser.threadSettingsOwner(line: fork))
  }

  /// ⟲ Delta 5 / the rotation's capture: a Codex reply is kept whole (there is no spool and no transcript
  /// turn to fill it in later), so a handoff over 1 KB reaches the capture with its end marker.
  func testACodexReplyIsKeptWhole() {
    let reply = "COMMANDOS-HANDOFF-BEGIN 0123456789abcdef\n" + String(repeating: "x", count: 5_000)
      + "\nCOMMANDOS-HANDOFF-END 0123456789abcdef"
    let object: [String: Any] = [
      "timestamp": "2026-10-08T17:46:44.557Z", "type": "event_msg",
      "payload": ["type": "task_complete", "turn_id": "t1", "last_agent_message": reply],
    ]
    let line = CodexRolloutRecordParser.parse(line: try! JSONSerialization.data(withJSONObject: object))
    guard case .turnEnded(let end)? = line.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind
    else { return XCTFail("no turn end") }
    XCTAssertEqual(end.replyHead, reply)
    XCTAssertEqual(end.replyLength, reply.utf8.count)
    XCTAssertEqual(end.replyMarkers, ["0123456789abcdef"])
  }

  /// ⟲ `token_count`: Codex's window, the last turn's total, the rate limits and the reached type.
  func testTokenCount() throws {
    let lines = try parsed("codex/rollout-shapes.jsonl")
    guard case .tokenCount(let count) = lines[4].record else { return XCTFail("\(lines[4].record)") }
    XCTAssertEqual(count.windowTokens, 258_400)
    XCTAssertEqual(count.lastTotalTokens, 16_707)
    XCTAssertEqual(count.rateLimits?.primary?.windowMinutes, 10_080)
    XCTAssertEqual(count.rateLimits?.primary?.resetsAt, Date(timeIntervalSince1970: 1_791_968_433))
    XCTAssertNil(count.rateLimits?.secondary)
    XCTAssertNil(count.rateLimits?.reachedType)
    XCTAssertEqual(count.rateLimits?.planType, "pro")
    XCTAssertEqual(lines[4].at, SignalTime.isoDate("2026-10-07T22:00:03.001Z"))
  }

  /// ⟲ `task_started` starts work; `task_complete` without an error is a clean turn end with the reply.
  func testTaskStartedAndCleanTaskComplete() throws {
    let lines = try parsed("codex/rollout-shapes.jsonl")
    XCTAssertEqual(
      lines[2].record,
      .turnStarted(
        turnID: "00000000-0000-4000-8000-000000000202", windowTokens: 258_400,
        rootTurnID: "00000000-0000-4000-8000-000000000202"))
    XCTAssertEqual(lines[2].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind, .turnStarted(turnID: "00000000-0000-4000-8000-000000000202"))
    XCTAssertEqual(
      lines[5].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind,
      .turnEnded(TurnEnd(turnID: "00000000-0000-4000-8000-000000000202", replyHead: "ok", replyLength: 2, replyMarkers: [])))
  }

  /// ⟲ review-cxw R1, C0b2 delta 3: `turn_aborted` — live on 0.161.0, where Esc wrote it with the turn's
  /// own `turn_id` and no `task_complete` — is an interrupted turn, never a turn end, and not provisional.
  func testTurnAbortedIsAnInterruptedTurn() throws {
    let interrupted = try parsed(C0b2Fixture.path).filter { $0.record.isAborted }
    XCTAssertEqual(interrupted.count, 1, "the fixture moved")
    let line = try XCTUnwrap(interrupted.first)
    let started = try C0b2Fixture.records(session: "A", turns: ["T4"]).map(CodexRolloutRecordParser.parse(line:)).first
    guard case .turnStarted(let turnID?, _, _)? = started?.record else { return XCTFail("\(String(describing: started))") }
    XCTAssertEqual(line.record, .turnAborted(turnID: turnID))
    XCTAssertFalse(line.record.isProvisional)
    XCTAssertEqual(line.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind, .turnAborted(turnID: turnID))
  }

  /// ⟲ C0b2: of every record 0.161.0 wrote live, only the compaction is still provisional.
  func testOnlyTheCompactionIsProvisionalOn0161() throws {
    let provisional = try parsed(C0b2Fixture.path).map(\.record).filter(\.isProvisional)
    XCTAssertEqual(provisional, [.compacted])
  }

  /// ⟲ A1: `task_complete` with an error is a failed turn, not a turn end.
  func testTaskCompleteWithAnErrorIsAFailedTurn() throws {
    let lines = try parsed("codex/rollout-shapes.jsonl")
    guard case .turnFailed(let failure)? = lines[6].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind else { return XCTFail("\(lines[6])") }
    XCTAssertEqual(failure.error, "other")
    XCTAssertEqual(failure.kind, .other)
  }

  /// ⟲ The synthetic limit hit: `rate_limit_reached_type` on the token count, then `task_complete`
  /// with `usage_limit_exceeded`. Weekly window (Pro), reset from the full window.
  func testSyntheticUsageLimit() throws {
    let lines = try parsed("codex/rate-limit-hit.synthetic.jsonl")
    let codex = Subscription.codexPersonal
    let weekly = UsageLimitHit(
      subscription: codex, window: .weekly, resetsAt: Date(timeIntervalSince1970: 1_791_968_433), observedAt: lines[1].at!)
    XCTAssertEqual(lines[1].signal(generation: 1, subscription: codex, receivedAt: Clock.at(0))?.kind, .limitReported(weekly))
    let failed = UsageLimitHit(subscription: codex, window: .unknown, resetsAt: nil, observedAt: lines[2].at!)
    XCTAssertEqual(
      lines[2].signal(generation: 1, subscription: codex, receivedAt: Clock.at(0))?.kind,
      .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(failed),
        message: "You've hit your usage limit. Try again at Oct 14, 2026 7:00 PM.",
        turnID: "00000000-0000-4000-8000-000000000205")))
  }

  /// `context_window_exceeded` is Codex's own "full" (CX8; the stand-in's record is `Cx8Fixture`'s F1).
  func testContextWindowExceededIsAFullContext() {
    let line = Data(#"{"timestamp":"2026-10-07T23:00:00Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"m","codex_error_info":"context_window_exceeded"}}}"#.utf8)
    XCTAssertEqual(
      CodexRolloutRecordParser.parse(line: line).signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind,
      .turnFailed(
        TurnFailure(
          error: "context_window_exceeded", kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)),
          message: "m")))
  }

  /// ⟲ `codex_error_info` in its object form (binary hint) keeps the kind and its reset time.
  func testErrorInfoObjectForm() {
    let line = Data(#"{"timestamp":"2026-10-07T23:00:00Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"m","codex_error_info":{"usage_limit_exceeded":{"resets_at":1791968433}}}}}"#.utf8)
    guard case .turnCompleted(let completion) = CodexRolloutRecordParser.parse(line: line).record else { return XCTFail() }
    XCTAssertEqual(
      completion.error, CodexTurnError(kind: "usage_limit_exceeded", message: "m", resetsAt: Date(timeIntervalSince1970: 1_791_968_433)))
  }

  /// ⟲ User and agent messages; Codex's own context items are not the user's prompt; markers in the
  /// user prompt are on record (A11).
  func testUserAndAgentMessages() throws {
    let lines = try parsed("codex/rollout-messages.synthetic.jsonl")
    XCTAssertEqual(lines[1].record, .sessionMeta(cliVersion: "0.157.1", threadID: "00000000-0000-4000-8000-000000000301"))
    XCTAssertEqual(lines[2].record, .other(type: "response_item/message/developer"))
    guard case .userMessage(_, let isContext) = lines[3].record else { return XCTFail("\(lines[3].record)") }
    XCTAssertTrue(isContext)
    XCTAssertNil(lines[3].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0)))
    XCTAssertEqual(lines[5].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind, .promptRecorded(markers: ["1a2b3c4d"]))
    XCTAssertEqual(lines[6].record, .agentMessage(text: "ok COMMANDOS-READY 9f8e7d6c5b4a3210"))
    guard case .turnEnded(let end)? = lines[7].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind else { return XCTFail() }
    XCTAssertEqual(end.replyMarkers, ["9f8e7d6c5b4a3210"])
  }

  /// ⟲ Compaction names from the binary: the `compacted` item and `context_compacted` event.
  func testCompactionRecords() throws {
    XCTAssertEqual(try parsed("codex/rollout-messages.synthetic.jsonl")[8].record, .compacted)
    let event = Data(#"{"timestamp":"2026-10-07T23:00:00Z","type":"event_msg","payload":{"type":"context_compacted"}}"#.utf8)
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: event).record, .compacted)
  }

  /// ⟲ Unknown records are ignored; a broken line holds (fail closed).
  func testUnknownAndMalformedRecords() throws {
    let lines = try parsed("codex/rollout-shapes.jsonl")
    XCTAssertEqual(lines[3].record, .other(type: "token_usage_record"))
    XCTAssertNil(lines[3].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0)))
    let broken = CodexRolloutRecordParser.parse(line: Data("{\"type\":\"event_m".utf8))
    guard case .unrecognized? = broken.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind else { return XCTFail() }
  }

  func testContextItemsAreRecognized() {
    XCTAssertTrue(CodexContextItem.matches("<environment_context>\n</environment_context>"))
    XCTAssertTrue(CodexContextItem.matches("  <user_instructions>x"))
    XCTAssertTrue(CodexContextItem.matches("# AGENTS.md instructions for /private/tmp/x"))
    XCTAssertTrue(CodexContextItem.matches("<codex_internal_context source=\"goal\">\nx"), "C0b2: a tag with attributes")
    XCTAssertFalse(CodexContextItem.matches("<b> is bold"))
    XCTAssertFalse(CodexContextItem.matches("fix the <div> layout"))
  }
}

extension CodexRolloutRecord {
  var isAborted: Bool {
    if case .turnAborted = self { return true }
    return false
  }
}
