import XCTest
@testable import UsageCore

/// S1.2 — Claude `get_usage` parser on S0's live captures (plan §7; S0 findings 1, 2, 4).
final class ClaudeUsageParserTests: XCTestCase {
  private struct NotAReading: Error {}

  private let observed = Date(timeIntervalSince1970: 1_790_000_000)

  private func parse(_ fixture: String) throws -> ProbeOutcome {
    let stdout = fixture.hasPrefix("synthetic/") ? try Fixture.data(fixture) : try Fixture.streamLine(fixture)
    return ClaudeUsageParser.parse(stdout: stdout, observedAt: observed)
  }

  private func reading(_ fixture: String) throws -> UsageReading {
    let outcome = try parse(fixture)
    guard case .reading(let reading) = outcome else {
      XCTFail("expected a reading from \(fixture), got \(outcome)")
      throw NotAReading()
    }
    return reading
  }

  func testParsesTheLiveMaxReply() throws {
    let reading = try reading("claude/get-usage-max-live.json")
    XCTAssertEqual(reading.plan, "max")
    XCTAssertEqual(reading.source, .live)
    XCTAssertEqual(reading.observedAt, observed)
    XCTAssertEqual(reading.fiveHour?.usedPercent, 5)
    XCTAssertEqual(reading.fiveHour?.resetsAt, ParsingSupport.isoDate("2026-09-28T19:59:59.711474+00:00"))
    XCTAssertNotNil(reading.weekly)
    XCTAssertEqual(reading.weekly?.resetsAt, ParsingSupport.isoDate("2026-09-30T18:59:59.711495+00:00"))
  }

  /// ⟲ S0 finding 2: `seven_day_breakdown.as_of` is carried as the data's own fetch time.
  func testCarriesTheServerAsOfTime() throws {
    let reading = try reading("claude/get-usage-max-from-snapshot.json")
    XCTAssertEqual(reading.dataAsOf, ParsingSupport.isoDate("2026-09-28T19:21:35.748980+00:00"))
    XCTAssertEqual(reading.source, .live)
  }

  /// ⟲ Claude's model buckets are 7-day windows by name, and the reading says so: their label stays
  /// "weekly", while a bucket of unknown length reads "limit".
  func testModelBucketsAreSevenDayWindows() throws {
    let reading = try reading("claude/get-usage-max-live.json")
    XCTAssertEqual(reading.perModel["fable"]?.windowMinutes, 7 * 24 * 60)
    XCTAssertEqual(reading.perModel["fable"]?.placement, .weekly, "every Claude model bucket is weekly")
  }

  /// ⟲ S0 finding 4: per-model weekly data comes from `model_scoped`; the null legacy
  /// `seven_day_opus` / `seven_day_sonnet` keys are tolerated and add nothing.
  func testPerModelComesFromModelScoped() throws {
    let reading = try reading("claude/get-usage-max-live.json")
    XCTAssertEqual(Array(reading.perModel.keys), ["fable"])
    XCTAssertEqual(reading.perModel["fable"]?.usedPercent, 0)
    XCTAssertEqual(reading.perModel["fable"]?.resetsAt, ParsingSupport.isoDate("2026-09-30T19:00:00+00:00"))
  }

  /// ⟲ S0 finding 1: a reply without `limits` is the CLI replaying an old snapshot after a failed
  /// fetch — marked `.fallbackSnapshot`, not `.live`.
  func testReplyWithoutLimitsIsTheFallbackSnapshot() throws {
    let reading = try reading("claude/get-usage-seeded-fallback.from-source.json")
    XCTAssertEqual(reading.source, .fallbackSnapshot)
    XCTAssertEqual(reading.fiveHour?.usedPercent, 5, "the old numbers are kept, to show as stale")
  }

  /// ⟲ S0 finding 1: signed in but `rate_limits: null` → unavailable("usage unreadable").
  func testNullRateLimitsWhileSignedInIsUsageUnreadable() throws {
    XCTAssertEqual(try parse("claude/get-usage-unavailable.from-source.json"), .failure(.usageUnreadable))
    XCTAssertEqual(UsageFailure.usageUnreadable.shortReason, "usage unreadable")
  }

  /// ⟲ A3: signed out is a success reply with no plan — "not signed in", never unsupported.
  func testLoggedOutReplyIsUnavailableNotSignedIn() throws {
    XCTAssertEqual(try parse("claude/get-usage-logged-out.json"), .failure(.notSignedIn))
    XCTAssertEqual(UsageFailure.notSignedIn.shortReason, "not signed in")
  }

  func testSignedInWithoutPlanLimitsIsUnsupported() throws {
    XCTAssertEqual(try parse("synthetic/claude-get-usage-no-limits.jsonl"), .unsupported)
  }

  func testErrorEnvelopesAreFailures() throws {
    XCTAssertEqual(try parse("claude/get-usage-error-bad-request.json"), .failure(.providerError))
    XCTAssertEqual(try parse("claude/get-usage-error-not-supported.from-source.json"), .failure(.providerError))
  }

  /// ⟲ No token retention: an injected credential field decodes fine and reaches no model value.
  func testInjectedCredentialFieldIsDropped() throws {
    let reading = try reading("synthetic/claude-get-usage-with-token.jsonl")
    XCTAssertEqual(reading.fiveHour?.usedPercent, 40)
    XCTAssertEqual(Set(reading.perModel.keys), ["fable"])
    XCTAssertFalse(String(describing: reading).contains("\"x\""), "the injected value leaked into the model")
  }

  func testMalformedAndMissingAnswersFailClosed() {
    let cases: [String] = [
      "",
      "not json\n",
      #"{"type":"control_response","response":{"subtype":"success","request_id":"other","response":{}}}"#,
      #"{"type":"control_response","response":{"subtype":"success","request_id":"u1","response":{}}}"#,
      #"{"type":"control_response","response":{"subtype":"success","request_id":"u1"}}"#,
    ]
    for text in cases {
      XCTAssertEqual(
        ClaudeUsageParser.parse(stdout: Data(text.utf8), observedAt: observed), .failure(.malformed), text)
    }
  }

  /// ⟲ Review HIGH-1: a reply with no 5-hour and no weekly numbers is not a reading. Accepting it
  /// would show "fresh, 0 % used" — full headroom on an account we know nothing about.
  func testReplyWithNoWindowsIsMalformed() {
    let text = #"{"type":"control_response","response":{"subtype":"success","request_id":"u1","response":{"subscription_type":"max","rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":null,"model_scoped":[{"display_name":"Fable","utilization":3,"resets_at":null}],"limits":[]}}}}"#
    XCTAssertEqual(ClaudeUsageParser.parse(stdout: Data(text.utf8), observedAt: observed), .failure(.malformed))
  }

  func testNullUtilizationDropsOnlyThatWindow() {
    let text = #"{"type":"control_response","response":{"subtype":"success","request_id":"u1","response":{"subscription_type":"pro","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":null,"resets_at":null},"seven_day":{"utilization":7.5,"resets_at":null},"seven_day_opus":null,"limits":[]}}}}"#
    guard case .reading(let reading) = ClaudeUsageParser.parse(stdout: Data(text.utf8), observedAt: observed) else {
      return XCTFail("expected a reading")
    }
    XCTAssertNil(reading.fiveHour)
    XCTAssertEqual(reading.weekly, UsageWindow(usedPercent: 7.5))
    XCTAssertNil(reading.dataAsOf, "as_of is optional")
    XCTAssertEqual(reading.source, .live)
  }

  func testHasAnswerOnlyForOurRequest() throws {
    XCTAssertTrue(ClaudeUsageParser.hasAnswer(in: try Fixture.streamLine("claude/get-usage-max-live.json")))
    XCTAssertFalse(ClaudeUsageParser.hasAnswer(in: Data(#"{"type":"system","subtype":"init"}"#.utf8)))
  }

  func testErrorTextClassification() {
    XCTAssertEqual(ParsingSupport.classifyError("HTTP 401 Unauthorized"), .authRejected)
    XCTAssertEqual(ParsingSupport.classifyError("Not logged in · Please run /login"), .notSignedIn)
    XCTAssertEqual(ParsingSupport.classifyError("Too Many Requests"), .rateLimited)
    XCTAssertEqual(ParsingSupport.classifyError("boom"), .providerError)
    XCTAssertEqual(ParsingSupport.classifyError(nil), .providerError)
  }
}
