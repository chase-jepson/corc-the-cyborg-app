import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #3 — `ClaudeHookEvent` for `signals.jsonl`: every §3.3 event, one test per kind (A4), read from
/// C0's captured hook stdin through the same projection the helper writes. Plus the spool rules:
/// other generations ignored, no `tool_input`, lines under 4 KB.
final class ClaudeHookEventTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 3, subscription: testAccount)

  /// The C0 stdin of `event`, projected by the helper's code and read back by the app's code.
  private func event(_ name: String, run: String? = nil, occurrence: Int = 0,
                     file: StaticString = #filePath, line: UInt = #line) throws -> ClaudeHookEvent {
    let stdin = try Fixture.hookStdin(name, run: run, occurrence: occurrence, file: file, line: line)
    let spoolLine = ClaudeHookProjection.line(stdin: stdin, event: name, agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: spoolLine) else {
      XCTFail("not a hook line: \(String(decoding: spoolLine, as: UTF8.self))", file: file, line: line)
      throw Fixture.FixtureError.missing(name)
    }
    XCTAssertEqual(hook.missingFields, [], "C0's own capture lacks no expected field", file: file, line: line)
    return hook
  }

  // MARK: One test per event kind

  func testSessionStartStartupIsAFreshStart() throws {
    let hook = try event("SessionStart")
    XCTAssertEqual(hook.kind, .sessionStart(.startup))
    XCTAssertEqual(hook.signal.kind, .sessionStarted(.startup))
    XCTAssertEqual(hook.sessionID, "00000000-0000-4000-8000-000000000001")
    XCTAssertEqual(
      hook.transcriptPath,
      "/private/tmp/user-root/.claude/projects/-private-tmp-commandos-test-work/00000000-0000-4000-8000-000000000001.jsonl")
  }

  func testSessionStartCompactIsNotAFreshStart() throws {
    XCTAssertEqual(try event("SessionStart", occurrence: 1).signal.kind, .sessionStarted(.compact))
  }

  /// ⟲ `UserPromptSubmit` carries the `prompt_id`; the prompt body itself is not spooled.
  func testUserPromptSubmitStartsATurnWithItsPromptID() throws {
    let hook = try event("UserPromptSubmit")
    XCTAssertEqual(hook.promptID, "00000000-0000-4000-8000-000000000002")
    XCTAssertEqual(hook.signal.kind, .promptSubmitted(promptID: "00000000-0000-4000-8000-000000000002", markers: []))
  }

  func testPreToolUseIsWork() throws {
    XCTAssertEqual(try event("PreToolUse").signal.kind, .toolStarted(name: "Bash"))
  }

  func testPostToolUseIsWork() throws {
    XCTAssertEqual(try event("PostToolUse").signal.kind, .toolFinished(name: "Bash"))
  }

  /// ⟲ `PermissionRequest` → a permission prompt shows.
  func testPermissionRequestIsAPrompt() throws {
    XCTAssertEqual(try event("PermissionRequest").signal.kind, .permissionRequested(tool: "Bash"))
    XCTAssertEqual(try event("PermissionRequest", occurrence: 1).signal.kind, .permissionRequested(tool: "mcp__c0probe__ping"))
  }

  /// ⟲ `Notification` is classified by `notification_type`: C0's capture is `idle_prompt`.
  func testNotificationIdlePromptIsClassified() throws {
    XCTAssertEqual(try event("Notification").signal.kind, .notice(.idlePrompt))
  }

  /// ⟲ The holding and the limit-resume notice types (A2, A4).
  func testNotificationTypesAreClassified() {
    XCTAssertEqual(AgentNotice(notificationType: "permission_prompt"), .permissionPrompt)
    XCTAssertEqual(AgentNotice(notificationType: "elicitation_dialog"), .elicitationDialog)
    XCTAssertEqual(AgentNotice(notificationType: "auth_success"), .authSuccess)
    XCTAssertEqual(AgentNotice(notificationType: "quota_auto_resume_fired"), .autoResume(.fired))
    XCTAssertEqual(AgentNotice(notificationType: "quota_auto_resume_stale"), .autoResume(.stale))
    XCTAssertEqual(AgentNotice(notificationType: "quota_auto_resume_disabled"), .autoResume(.disabled))
    XCTAssertEqual(AgentNotice(notificationType: "new_kind"), .other("new_kind"))
  }

  func testPreCompactStartsACompaction() throws {
    XCTAssertEqual(try event("PreCompact").kind, .preCompact(trigger: "manual"))
    XCTAssertEqual(try event("PreCompact").signal.kind, .compactionStarted)
  }

  /// ⟲ Q117 (Chase, 2026-10-12): the signal says whose compaction it was — the owner's `/compact` ("manual"), or
  /// Claude's own ("auto", or no word at all: never taken for the owner's).
  func testPostCompactEndsACompactionAndSaysWhoseItWas() throws {
    XCTAssertEqual(try event("PostCompact").kind, .postCompact(trigger: "manual"))
    XCTAssertEqual(try event("PostCompact").signal.kind, .compactionFinished(postTokens: nil, byOwner: true))
    for trigger: String? in ["auto", nil, "MANUAL", "other"] {
      var fields: [String: Any] = [
        "hook_event_name": "PostCompact", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl",
      ]
      if let trigger { fields["trigger"] = trigger }
      let stdin = try JSONSerialization.data(withJSONObject: fields)
      let spoolLine = ClaudeHookProjection.line(stdin: stdin, event: "PostCompact", agent: testAgent, generation: 3, at: Clock.at(1))
      guard case .hook(let hook) = reader.read(line: spoolLine) else { return XCTFail("not a hook line") }
      XCTAssertEqual(hook.signal.kind, .compactionFinished(postTokens: nil, byOwner: false), "\(String(describing: trigger))")
    }
  }

  /// ⟲ `Stop` is the clean turn end: prompt id, reply head and markers, background-task count.
  func testStopIsACleanTurnEnd() throws {
    let hook = try event("Stop")
    XCTAssertEqual(
      hook.signal.kind,
      .turnEnded(
        TurnEnd(
          promptID: "00000000-0000-4000-8000-000000000002", replyHead: "ok", replyLength: 2, replyMarkers: [],
          backgroundTaskCount: 0)))
  }

  private func stopFailure(_ stdin: Data) throws -> ClaudeHookEvent {
    let line = ClaudeHookProjection.line(stdin: stdin, event: "StopFailure", agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line) else { throw Fixture.FixtureError.missing("StopFailure") }
    return hook
  }

  /// ⟲ I31: `rate_limit` is a usage limit on this pane's account, with no reset time in the hook.
  func testStopFailureRateLimitIsAUsageLimit() throws {
    let hook = try stopFailure(try XCTUnwrap(try Fixture.lines("claude/rate-limit-hit.synthetic.jsonl").last))
    let hit = UsageLimitHit(subscription: testAccount, window: .unknown, resetsAt: nil, observedAt: Clock.at(1))
    XCTAssertEqual(hook.signal.kind, .turnFailed(TurnFailure(error: "rate_limit", kind: .usageLimit(hit))))
  }

  /// ⟲ R-C8: `invalid_request` with a reply starting "Prompt is too long" is a full context.
  func testStopFailurePromptTooLongIsAFullContext() throws {
    let hook = try stopFailure(try XCTUnwrap(try Fixture.lines("claude/prompt-too-long.synthetic.jsonl").last))
    XCTAssertEqual(
      hook.signal.kind,
      .turnFailed(TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))))
  }

  /// ⟲ R-C8: `invalid_request` alone is shared by other bad requests — without the prefix it is a
  /// plain failed turn, never a full context.
  func testInvalidRequestWithoutThePrefixIsAFailedTurn() throws {
    let stdin = Data(#"{"hook_event_name":"StopFailure","session_id":"s","transcript_path":"/private/tmp/t.jsonl","error":"invalid_request","last_assistant_message":"API Error: tool schema is invalid"}"#.utf8)
    XCTAssertEqual(try stopFailure(stdin).signal.kind, .turnFailed(TurnFailure(error: "invalid_request", kind: .other)))
    let otherError = Data(#"{"hook_event_name":"StopFailure","session_id":"s","transcript_path":"/private/tmp/t.jsonl","error":"overloaded","last_assistant_message":"Prompt is too long"}"#.utf8)
    XCTAssertEqual(try stopFailure(otherError).signal.kind, .turnFailed(TurnFailure(error: "overloaded", kind: .other)))
  }

  /// ⟲ I31: any other error — and C0's real `authentication_failed` — is a failed turn.
  func testOtherStopFailureIsAFailedTurn() throws {
    XCTAssertEqual(try event("StopFailure").signal.kind, .turnFailed(TurnFailure(error: "authentication_failed", kind: .other)))
  }

  /// The projection keeps the token counts of `error_details`, never its text.
  func testProjectionKeepsOverflowTokenCountsOnly() throws {
    let stdin = Data(#"{"hook_event_name":"StopFailure","session_id":"s","transcript_path":"/private/tmp/t.jsonl","error":"invalid_request","error_details":"prompt is too long: 1012345 tokens > 1000000 maximum","last_assistant_message":"Prompt is too long"}"#.utf8)
    let line = ClaudeHookProjection.line(stdin: stdin, event: "StopFailure", agent: testAgent, generation: 3, at: Clock.at(1))
    XCTAssertFalse(String(decoding: line, as: UTF8.self).contains("maximum"))
    XCTAssertEqual(
      try stopFailure(stdin).signal.kind,
      .turnFailed(
        TurnFailure(
          error: "invalid_request",
          kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: 1_012_345, limitTokens: 1_000_000)))))
  }

  func testSessionEndIsTheEnd() throws {
    XCTAssertEqual(try event("SessionEnd").signal.kind, .sessionEnded(reason: "prompt_input_exit"))
    XCTAssertEqual(try event("SessionEnd", run: "sb").signal.kind, .sessionEnded(reason: "other"))
  }

  /// ⟲ An event name CommandOS does not know holds (fail closed).
  func testUnknownEventIsUnrecognized() {
    let line = ClaudeHookProjection.line(
      stdin: Data(#"{"hook_event_name":"PostToolUseFailure","session_id":"s"}"#.utf8), event: "PostToolUseFailure",
      agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.kind, .unknown("PostToolUseFailure"))
    guard case .unrecognized = hook.signal.kind else { return XCTFail("\(hook.signal.kind)") }
  }

  // MARK: Spool rules

  /// ⟲ I3: lines of another generation of the same agent are ignored.
  func testLinesOfAnotherGenerationAreIgnored() throws {
    let stdin = try Fixture.hookStdin("Stop")
    let old = ClaudeHookProjection.line(stdin: stdin, event: "Stop", agent: testAgent, generation: 2, at: Clock.at(1))
    XCTAssertEqual(reader.read(line: old), .otherGeneration(2))
    XCTAssertNil(reader.read(line: old).signal(generation: 3, receivedAt: Clock.at(2)))
  }

  func testLinesOfAnotherAgentAreIgnored() throws {
    let other = ClaudeHookProjection.line(
      stdin: try Fixture.hookStdin("Stop"), event: "Stop", agent: "someone-else", generation: 3, at: Clock.at(1))
    XCTAssertEqual(reader.read(line: other), .otherAgent("someone-else"))
  }

  /// ⟲ An unreadable spool line becomes an unrecognized signal of this generation: hold.
  func testUnreadableSpoolLineHolds() {
    let entry = reader.read(line: Data("{\"v\":1,\"src\":\"hook\",\"gen\":3,\"at\":1,\"ev".utf8))
    guard case .unreadable = entry else { return XCTFail("\(entry)") }
    guard case .unrecognized? = entry.signal(generation: 3, receivedAt: Clock.at(2))?.kind else {
      return XCTFail("no hold")
    }
    XCTAssertEqual(reader.read(line: Data(#"{"v":2,"src":"hook","gen":3,"at":1}"#.utf8)),
                   .unreadable("A signal line has an unknown format version."))
  }

  /// ⟲ Review #5: a skipped line, a reset or a lost file may hide a signal: it holds like an
  /// unrecognized one. A line is read as usual.
  func testLossyTailEventsHold() throws {
    for event in [JSONLTailEvent.gap(skippedBytes: 9), .reset(.truncated), .reset(.replaced), .fileMissing] {
      guard case .unrecognized(let reason)? = reader.signal(for: event, receivedAt: Clock.at(2))?.kind else {
        return XCTFail("\(event) held nothing")
      }
      XCTAssertTrue(reason.hasPrefix("Corc may have missed a signal"), reason)
    }
    let stop = ClaudeHookProjection.line(stdin: try Fixture.hookStdin("Stop"), event: "Stop", agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .turnEnded? = reader.signal(for: .line(stop.dropLast()), receivedAt: Clock.at(2))?.kind else { return XCTFail() }
    let machine = AgentInputStateMachine.claudeAtPrompt()
      .applying(reader.signal(for: .reset(.replaced), receivedAt: Clock.at(6)).map { AgentSignal(generation: 1, at: $0.at, kind: $0.kind) }!)
    XCTAssertFalse(machine.injectionVerdict(for: .message, now: Clock.at(10), context: openContext()).isAllowed)
  }

  /// Hook stdin whose `tool_input` nests `depth` objects deep.
  private func deepStdin(depth: Int, event: String = "PermissionRequest") -> Data {
    let deep = String(repeating: #"{"a":"#, count: depth) + "1" + String(repeating: "}", count: depth)
    return Data(#"{"hook_event_name":"\#(event)","session_id":"s","transcript_path":"/private/tmp/t.jsonl","tool_name":"Bash","tool_input":\#(deep)}"#.utf8)
  }

  /// ⟲ Review-s5 advisory: a depth-300 `tool_input` is never decoded — the line projects normally, in a
  /// few milliseconds.
  func testDeepToolInputStillProjectsQuickly() {
    let start = Date()
    let line = ClaudeHookProjection.line(stdin: deepStdin(depth: 300), event: "PermissionRequest", agent: testAgent, generation: 3, at: Clock.at(1))
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.kind, .permissionRequest(tool: "Bash"))
    XCTAssertEqual(hook.missingFields, [])
  }

  /// Nesting past what Foundation's parser takes yields an unreadable line that holds — never a crash.
  func testTooDeepStdinIsUnreadableNotACrash() {
    let line = ClaudeHookProjection.line(stdin: deepStdin(depth: 5_000), event: "PermissionRequest", agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.kind, .unreadable)
    guard case .unrecognized = hook.signal.kind else { return XCTFail("\(hook.signal.kind)") }
  }

  /// `background_tasks` items are counted, never read, however deep they are.
  func testBackgroundTasksAreCountedNotRead() {
    let deep = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
    let stdin = Data(#"{"hook_event_name":"Stop","session_id":"s","transcript_path":"/private/tmp/t.jsonl","prompt_id":"p","last_assistant_message":"ok","background_tasks":[\#(deep),{"id":"t2"}]}"#.utf8)
    let line = ClaudeHookProjection.line(stdin: stdin, event: "Stop", agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line), case .stop(let end) = hook.kind else { return XCTFail("not a Stop") }
    XCTAssertEqual(end.backgroundTaskCount, 2)
  }

  /// ⟲ Advisory 5: the projection never copies `tool_input` or `tool_response` (they hold whole files).
  func testProjectionNeverCopiesToolInput() throws {
    for name in ["PreToolUse", "PermissionRequest", "PostToolUse"] {
      let line = ClaudeHookProjection.line(
        stdin: try Fixture.hookStdin(name), event: name, agent: testAgent, generation: 3, at: Clock.at(1))
      let text = String(decoding: line, as: UTF8.self)
      XCTAssertFalse(text.contains("c0-perm-probe"), name)
      XCTAssertFalse(text.contains("tool_input"), name)
      XCTAssertFalse(text.contains("tool_response"), name)
    }
  }

  /// ⟲ The prompt body is not spooled; only its markers are.
  func testProjectionKeepsPromptMarkersNotThePrompt() throws {
    let stdin = Data(#"{"hook_event_name":"UserPromptSubmit","session_id":"s","transcript_path":"/private/tmp/t.jsonl","prompt_id":"p","prompt":"[Corc message 1a2b3c4d] secret plan"}"#.utf8)
    let line = ClaudeHookProjection.line(stdin: stdin, event: "UserPromptSubmit", agent: testAgent, generation: 3, at: Clock.at(1))
    XCTAssertFalse(String(decoding: line, as: UTF8.self).contains("secret plan"))
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.signal.kind, .promptSubmitted(promptID: "p", markers: ["1a2b3c4d"]))
  }

  /// ⟲ One line, under 4 KB, even for a huge stdin (a prompt and a reply full of 64-hex runs, so the
  /// untrimmed projection is over the cap, a 200 KB reply, long ids and paths).
  func testProjectionLineStaysUnder4KB() {
    let hexes = (0..<2_000).map { String(repeating: String(format: "%08x", $0 * 7919), count: 8) }.joined(separator: " ")
    let reply = String(repeating: "é", count: 100_000) + " " + hexes
    let stdin = try! JSONSerialization.data(withJSONObject: [
      "hook_event_name": "Stop", "session_id": String(repeating: "s", count: 5000),
      "transcript_path": "/private/tmp/" + String(repeating: "p", count: 5000), "prompt_id": "p",
      "last_assistant_message": reply, "background_tasks": [], "prompt": hexes,
    ])
    let line = ClaudeHookProjection.line(stdin: stdin, event: "Stop", agent: testAgent, generation: 3, at: Clock.at(1))
    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    XCTAssertEqual(line.last, UInt8(ascii: "\n"))
    XCTAssertEqual(line.dropLast().firstIndex(of: UInt8(ascii: "\n")), nil, "one line")
    guard case .hook(let hook) = reader.read(line: line), case .stop = hook.kind else { return XCTFail("not a Stop") }
    XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(#""trimmed":true"#), "the cap was what kept it short")
  }

  /// ⟲ Stdin that is not JSON still yields one line, and reading it holds.
  func testUnreadableStdinYieldsAHoldingLine() {
    let line = ClaudeHookProjection.line(stdin: Data("not json".utf8), event: "Stop", agent: testAgent, generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.kind, .unreadable)
    guard case .unrecognized = hook.signal.kind else { return XCTFail("a Stop that could not be read was trusted") }
  }

  /// ⟲ `missing` lists the expected fields an event lacked; a SessionStart without `source` is not trusted.
  func testMissingFieldsAreListedAndUntrustedStartsHold() {
    let line = ClaudeHookProjection.line(
      stdin: Data(#"{"hook_event_name":"SessionStart","session_id":"s"}"#.utf8), event: "SessionStart", agent: testAgent,
      generation: 3, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("not a hook line") }
    XCTAssertEqual(hook.missingFields, ["transcript_path", "source"])
    guard case .unrecognized = hook.signal.kind else { return XCTFail("\(hook.signal.kind)") }
  }
}
