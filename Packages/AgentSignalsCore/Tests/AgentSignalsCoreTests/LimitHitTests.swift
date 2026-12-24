import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #10 — limit hits for both providers, built as SessionAllocation's `UsageLimitHit` on the pane's
/// account: the window kind, and a reset time only when the record has one — never parsed from the
/// text, never guessed.
final class LimitHitTests: XCTestCase {
  /// ⟲ Claude's `rateLimitType` names the window.
  func testClaudeWindowKinds() {
    XCTAssertEqual(UsageLimitWindow(claudeRateLimitType: "five_hour"), .fiveHour)
    XCTAssertEqual(UsageLimitWindow(claudeRateLimitType: "seven_day"), .weekly)
    XCTAssertEqual(UsageLimitWindow(claudeRateLimitType: "seven_day_opus"), .modelBucket("opus"))
    XCTAssertEqual(UsageLimitWindow(claudeRateLimitType: "overage"), .unknown)
    XCTAssertEqual(UsageLimitWindow(claudeRateLimitType: nil), .unknown)
  }

  /// ⟲ Codex windows by length: up to a day is the 5-hour window, longer is weekly (Pro: weekly only).
  func testCodexWindowKinds() {
    XCTAssertEqual(UsageLimitWindow(codexWindowMinutes: 300), .fiveHour)
    XCTAssertEqual(UsageLimitWindow(codexWindowMinutes: 10_080), .weekly)
    XCTAssertEqual(UsageLimitWindow(codexWindowMinutes: nil), .unknown)
  }

  /// ⟲ Claude's `StopFailure` knows no reset time: none is made up from the reply text
  /// ("You've hit your session limit · resets 7pm").
  func testStopFailureCarriesNoGuessedResetTime() throws {
    let stdin = try XCTUnwrap(try Fixture.lines("claude/rate-limit-hit.synthetic.jsonl").last)
    let line = ClaudeHookProjection.line(stdin: stdin, event: "StopFailure", agent: testAgent, generation: 1, at: Clock.at(1))
    guard case .hook(let hook) = SignalSpoolReader(agent: nil, generation: 1, subscription: testAccount).read(line: line),
      case .stopFailure(let failure) = hook.kind, case .usageLimit(let hit) = failure.kind
    else { return XCTFail("not a usage-limit StopFailure") }
    XCTAssertNil(hit.resetsAt)
    XCTAssertEqual(hit.window, .unknown)
    XCTAssertEqual(hit.subscription, testAccount)
  }

  /// ⟲ A Codex hit with no full window has no window and no reset time.
  func testCodexReachedTypeWithNoFullWindowGuessesNothing() {
    let line = Data(#"{"timestamp":"2026-10-07T23:00:00Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":80,"window_minutes":300,"resets_at":1791421200},"rate_limit_reached_type":"workspace_owner_credits_depleted"}}}"#.utf8)
    let parsed = CodexRolloutRecordParser.parse(line: line)
    XCTAssertEqual(
      parsed.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind,
      .limitReported(UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: parsed.at!)))
  }

  /// ⟲ A later report of the same hit fills the window and reset time, never the other account's.
  func testReportsOfOneHitFillEachOther() {
    let fromHook = UsageLimitHit(subscription: testAccount, window: .unknown, resetsAt: nil, observedAt: Clock.at(6))
    let reset = Date(timeIntervalSince1970: 1_791_421_200)
    let fromTranscript = UsageLimitHit(subscription: testAccount, window: .fiveHour, resetsAt: reset, observedAt: Clock.at(7))
    XCTAssertEqual(
      fromHook.filling(from: fromTranscript),
      UsageLimitHit(subscription: testAccount, window: .fiveHour, resetsAt: reset, observedAt: Clock.at(6)))
    XCTAssertEqual(fromTranscript.filling(from: fromHook), fromTranscript)
    let otherAccount = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: Clock.at(7))
    XCTAssertEqual(fromHook.filling(from: otherAccount), fromHook)
  }
}
