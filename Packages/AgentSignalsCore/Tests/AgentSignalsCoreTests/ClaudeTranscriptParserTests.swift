import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #2 — `ClaudeTranscriptParser` + `ClaudeTurnAssembler` on C0's transcript fixtures (R-C1b, A4).
final class ClaudeTranscriptParserTests: XCTestCase {
  private func records(_ path: String) throws -> [ClaudeTranscriptRecord] {
    try Fixture.lines(path).map(ClaudeTranscriptParser.parse(line:))
  }

  private func assemble(_ records: [ClaudeTranscriptRecord]) -> [ClaudeTurn] {
    var assembler = ClaudeTurnAssembler()
    var turns: [ClaudeTurn] = []
    for record in records {
      let step = assembler.adding(record)
      assembler = step.assembler
      if let turn = step.turn { turns.append(turn) }
    }
    return turns
  }

  /// ⟲ C0: one MCP turn — prompt, thinking, two tool calls, the reply "ok", `stop_hook_summary`,
  /// `turn_duration`. One turn comes out, with the final reply and the last usage sample.
  func testOneTurnFromTheC0Transcript() throws {
    let turns = assemble(try records("claude/transcript-one-turn-sigterm.jsonl"))
    XCTAssertEqual(turns.count, 1)
    let turn = try XCTUnwrap(turns.first)
    XCTAssertEqual(turn.promptID, "00000000-0000-4000-8000-000000000008")
    XCTAssertEqual(turn.prompt?.text, "Call the ping tool of the c0probe MCP server once. Then reply with the word ok.")
    XCTAssertEqual(turn.finalText, "ok")
    XCTAssertEqual(turn.lastUsage?.contextTokens, 2 + 65 + 63_645)
    XCTAssertEqual(turn.lastUsage?.outputTokens, 4)
  }

  /// ⟲ A turn's records are read only at `turn_duration` (C0: the final record lands after `Stop`).
  func testNoTurnBeforeTurnDuration() throws {
    let all = try records("claude/transcript-one-turn-sigterm.jsonl")
    let cut = try XCTUnwrap(all.firstIndex { if case .turnDuration = $0 { true } else { false } })
    XCTAssertTrue(assemble(Array(all[..<cut])).isEmpty)
    XCTAssertEqual(assemble(Array(all[...cut])).count, 1)
  }

  /// ⟲ The final reply spans every record of the last assistant message; earlier messages are only
  /// in the turn text (markers can span records, advisory 6).
  func testFinalTextAcrossSeveralRecords() {
    let usage = ClaudeUsage(inputTokens: 1, cacheCreationInputTokens: 2, cacheReadInputTokens: 3, outputTokens: 4)
    let turns = assemble([
      .userPrompt(ClaudeUserPrompt(promptID: "p", text: "write the handoff", at: nil)),
      .assistant(ClaudeAssistantRecord(messageID: "m1", text: "Looking.", usage: usage, stopReason: "tool_use", at: nil)),
      .toolResult,
      .assistant(ClaudeAssistantRecord(messageID: "m2", text: "", usage: usage, stopReason: nil, at: nil)),
      .assistant(ClaudeAssistantRecord(messageID: "m2", text: "STATUS: working", usage: usage, stopReason: nil, at: nil)),
      .assistant(ClaudeAssistantRecord(messageID: "m2", text: "CORC-HANDOFF 00ff00ff", usage: usage, stopReason: "end_turn", at: nil)),
      .turnDuration(at: nil),
    ])
    XCTAssertEqual(turns.first?.finalText, "STATUS: working\nCORC-HANDOFF 00ff00ff")
    XCTAssertEqual(turns.first?.turnText, "Looking.\nSTATUS: working\nCORC-HANDOFF 00ff00ff")
  }

  /// ⟲ Sidechain (subagent) records are skipped.
  func testSidechainRecordsAreSkipped() {
    let line = Data(#"{"type":"assistant","isSidechain":true,"message":{"id":"m","content":[{"type":"text","text":"sub"}],"usage":{"input_tokens":1,"cache_creation_input_tokens":1,"cache_read_input_tokens":1,"output_tokens":1}}}"#.utf8)
    XCTAssertEqual(ClaudeTranscriptParser.parse(line: line), .sidechain)
  }

  /// ⟲ `compact_boundary` gives `postTokens` (C0: 66,019 → 11,780); the summary is not a prompt.
  func testCompactBoundary() throws {
    let all = try records("claude/compaction-and-turn-end.jsonl")
    guard case .compactBoundary(let compaction) = all[1] else { return XCTFail("\(all[1])") }
    XCTAssertEqual(compaction.trigger, "manual")
    XCTAssertEqual(compaction.preTokens, 66_019)
    XCTAssertEqual(compaction.postTokens, 11_780)
    XCTAssertEqual(all[2], .compactSummary)
    guard case .turnDuration = all[0] else { return XCTFail("\(all[0])") }
  }

  /// ⟲ The API-error record shape (C0, logged-out run) and the synthetic limit record: the reset time
  /// comes from `apiErrorParams.rate_limit_info.resetsAt`, never from the text.
  func testAPIErrorRecords() throws {
    guard case .apiError(let auth) = try records("claude/api-error-record-auth-failed.jsonl")[0] else {
      return XCTFail("not an API error")
    }
    XCTAssertEqual(auth.error, "authentication_failed")
    XCTAssertEqual(auth.kind, .other)
    guard case .apiError(let limit) = try records("claude/rate-limit-hit.synthetic.jsonl")[0] else {
      return XCTFail("not an API error")
    }
    XCTAssertEqual(limit.kind, .usageLimit(window: .fiveHour, resetsAt: Date(timeIntervalSince1970: 1_791_421_200)))
  }

  /// ⟲ R-C8: the main-chain "Prompt is too long" record (2.1.293 form) is a full context, with the
  /// token counts from `errorDetails`.
  func testPromptTooLongMainChainRecord() throws {
    let all = try records("claude/prompt-too-long.synthetic.jsonl")
    guard case .apiError(let error) = all[4] else { return XCTFail("\(all[4])") }
    XCTAssertEqual(
      error.kind,
      .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: 1_012_345, limitTokens: 1_000_000)))
    XCTAssertEqual(
      all[4].signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind,
      .turnFailed(
        TurnFailure(
          error: "invalid_request",
          kind: .contextExhausted(ContextExhaustion(source: .failedTurn, requestTokens: 1_012_345, limitTokens: 1_000_000)))))
  }

  /// ⟲ R-C8: an `invalid_request` record whose text does not start "Prompt is too long" is not a
  /// full context.
  func testInvalidRequestWithoutThePrefixIsNotAFullContext() {
    let line = Data(#"{"type":"assistant","isSidechain":false,"isApiErrorMessage":true,"error":"invalid_request","message":{"model":"<synthetic>","content":[{"type":"text","text":"API Error: 400 bad tool schema"}]}}"#.utf8)
    guard case .apiError(let error) = ClaudeTranscriptParser.parse(line: line) else { return XCTFail("not an API error") }
    XCTAssertEqual(error.kind, .other)
    XCTAssertNil(ClaudeTranscriptParser.parse(line: line).signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0)))
  }

  /// ⟲ Final #1: both real "Prompt is too long" records were subagent sidechains. The sidechain form
  /// (`isSidechain:true`, `agentId`) and its reactive compaction leave the main session unchanged.
  func testSidechainOverflowLeavesTheMainSessionUnchanged() throws {
    let all = try records("claude/prompt-too-long.synthetic.jsonl")
    XCTAssertEqual(all[2], .sidechain)
    XCTAssertEqual(all[3], .sidechain)
    let atPrompt = AgentInputStateMachine.claudeAtPrompt()
    let after = atPrompt.applying(
      all[2...3].compactMap { $0.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(6)) })
    XCTAssertEqual(after, atPrompt)
    XCTAssertEqual(after.state, .atPrompt(since: Clock.at(5)))
  }

  /// ⟲ Record types CommandOS does not use are ignored, not errors.
  func testUnknownTypesAreIgnored() throws {
    let all = try records("claude/transcript-one-turn-sigterm.jsonl")
    XCTAssertTrue(all.contains(.other(type: "cost-state")))
    XCTAssertTrue(all.contains(.other(type: "system/stop_hook_summary")))
    XCTAssertEqual(ClaudeTranscriptParser.parse(line: Data(#"{"type":"brand-new-kind"}"#.utf8)), .other(type: "brand-new-kind"))
    XCTAssertFalse(all.contains { if case .malformed = $0 { true } else { false } })
  }

  /// ⟲ Malformed: not JSON, no type, an assistant usage with a field missing.
  func testMalformedRecords() {
    for raw in ["{\"type\":\"assi", #"{"message":{}}"#,
                #"{"type":"assistant","message":{"id":"m","usage":{"input_tokens":1,"output_tokens":2}}}"#] {
      guard case .malformed = ClaudeTranscriptParser.parse(line: Data(raw.utf8)) else { return XCTFail(raw) }
    }
  }

  /// ⟲ Review #1, #13: records Claude writes itself — an interrupt, a local command's output — are not
  /// prompts: no prompt signal, and the turn they sit in goes on.
  func testClaudesOwnUserRecordsAreNotPrompts() {
    for text in ["[Request interrupted by user]", "<local-command-stdout>ok</local-command-stdout>", "<bash-input>ls</bash-input>",
                 "<command-name>/clear</command-name>"] {
      let line = try! JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": text]])
      let record = ClaudeTranscriptParser.parse(line: line)
      XCTAssertEqual(record, .other(type: "user/claude-own"), text)
      XCTAssertNil(record.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0)), text)
    }
    let reply = ClaudeAssistantRecord(messageID: "m", text: "done", usage: nil, stopReason: "end_turn", at: nil)
    let turns = [
      ClaudeTranscriptRecord.userPrompt(ClaudeUserPrompt(promptID: "p", text: "go", at: nil)),
      .other(type: "user/claude-own"), .assistant(reply), .turnDuration(at: nil),
    ].reduce(into: (ClaudeTurnAssembler(), [ClaudeTurn]())) { state, record in
      let step = state.0.adding(record)
      state.0 = step.assembler
      if let turn = step.turn { state.1.append(turn) }
    }.1
    XCTAssertEqual(turns.first?.promptID, "p")
    XCTAssertEqual(turns.first?.finalText, "done")
  }

  /// ⟲ Review-s5 advisory: a transcript line whose model-written tool input nests 300 deep reads as
  /// malformed at once — never a long decode or a crash in the app. A shallow one still parses.
  func testDeeplyNestedRecordIsMalformedQuickly() {
    let line = { (depth: Int) -> Data in
      let deep = String(repeating: #"{"a":"#, count: depth) + "1" + String(repeating: "}", count: depth)
      return Data(#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","name":"Bash","input":\#(deep)}]}}"#.utf8)
    }
    let start = Date()
    guard case .malformed = ClaudeTranscriptParser.parse(line: line(300)) else { return XCTFail("a 300-deep record parsed") }
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
    guard case .assistant = ClaudeTranscriptParser.parse(line: line(10)) else { return XCTFail("a 10-deep record did not parse") }
  }

  /// Tool results are not prompts.
  func testToolResultIsNotAPrompt() throws {
    let all = try records("claude/transcript-one-turn-sigterm.jsonl")
    XCTAssertEqual(all.filter { $0 == .toolResult }.count, 2)
    XCTAssertEqual(all.filter { if case .userPrompt = $0 { true } else { false } }.count, 1)
  }

  /// ⟲ The transcript's limit record becomes a limit signal; a prompt record carries its markers.
  func testTranscriptSignals() throws {
    let limit = try records("claude/rate-limit-hit.synthetic.jsonl")[0]
    guard case .limitReported(let hit)? = limit.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(0))?.kind else {
      return XCTFail("no limit signal")
    }
    XCTAssertEqual(
      hit,
      UsageLimitHit(
        subscription: testAccount, window: .fiveHour, resetsAt: Date(timeIntervalSince1970: 1_791_421_200),
        observedAt: SignalTime.isoDate("2026-10-07T22:40:56.558Z")!))
    let prompt = ClaudeTranscriptRecord.userPrompt(ClaudeUserPrompt(promptID: "p", text: "msg 1a2b3c4d", at: Clock.at(3)))
    XCTAssertEqual(prompt.signal(generation: 1, subscription: testAccount, receivedAt: Clock.at(9)), signal(.promptRecorded(markers: ["1a2b3c4d"]), at: 3))
  }
}
