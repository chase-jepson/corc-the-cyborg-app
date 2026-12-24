import XCTest
@testable import UsageCore

/// S1.3 — Codex `account/rateLimits/read` + `rateLimitsByLimitId`, and the rollout fallback (A6).
final class CodexUsageParserTests: XCTestCase {
  private let observed = Date(timeIntervalSince1970: 1_790_000_000)

  /// ⟲ S0 finding 5: the live app-server reply is camelCase (`usedPercent`, `windowDurationMins`,
  /// `resetsAt` in epoch seconds). Pro: weekly primary, null secondary, `rateLimitsByLimitId` holds
  /// only `codex` (the plan-wide limit), so there are no model-scoped limits.
  func testParsesTheLiveProReply() throws {
    let stdout = try Fixture.streamLine("codex/rate-limits-read-pro.json")
    let outcome = CodexUsageParser.parse(stdout: stdout, observedAt: observed)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    XCTAssertEqual(reading.plan, "pro")
    XCTAssertEqual(reading.source, .live)
    XCTAssertNil(reading.fiveHour)
    XCTAssertEqual(
      reading.weekly, UsageWindow(usedPercent: 0, resetsAt: Date(timeIntervalSince1970: 1_791_130_190), windowMinutes: 10_080))
    XCTAssertTrue(reading.perModel.isEmpty, "the codex entry repeats rateLimits and is not a model limit")
    XCTAssertTrue(CodexUsageParser.hasAnswer(in: stdout))
  }

  /// ⟲ S0 finding 5: the rollout event is snake_case (`used_percent`, `window_minutes`,
  /// `resets_at`) and is read with its own names.
  func testParsesTheLiveRolloutEvent() throws {
    let reading = try XCTUnwrap(
      CodexRolloutParser.newestReading(in: try Fixture.streamLine("codex/rollout-token-count-pro.json")))
    XCTAssertEqual(reading.source, .rollout)
    XCTAssertEqual(reading.observedAt, ParsingSupport.isoDate("2026-09-28T15:00:27.664Z"))
    XCTAssertEqual(reading.plan, "pro")
    XCTAssertNil(reading.fiveHour)
    XCTAssertEqual(
      reading.weekly, UsageWindow(usedPercent: 0, resetsAt: Date(timeIntervalSince1970: 1_791_130_190), windowMinutes: 10_080))
  }

  func testProPlanWeeklyPrimaryIsWeeklyAndHasNoFiveHourWindow() throws {
    let outcome = CodexUsageParser.parse(stdout: try Fixture.data("synthetic/codex-rate-limits-multi-limit.jsonl"), observedAt: observed)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    XCTAssertEqual(reading.plan, "pro")
    XCTAssertEqual(reading.source, .live)
    XCTAssertNil(reading.fiveHour, "a 10080-minute primary window must not read as a 5-hour window")
    XCTAssertEqual(
      reading.weekly, UsageWindow(usedPercent: 4, resetsAt: Date(timeIntervalSince1970: 1_790_615_711), windowMinutes: 10_080))
  }

  /// ⟲ Model-scoped limits come from `rateLimitsByLimitId`; the plan-wide limit is not repeated.
  func testModelScopedLimitsComeFromRateLimitsByLimitId() throws {
    let outcome = CodexUsageParser.parse(stdout: try Fixture.data("synthetic/codex-rate-limits-multi-limit.jsonl"), observedAt: observed)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading") }
    XCTAssertEqual(Array(reading.perModel.keys), ["gpt-5.3-codex-spark"])
    XCTAssertEqual(reading.perModel["gpt-5.3-codex-spark"]?.usedPercent, 7, "its weekly window, not its 5h one")
  }

  /// A reply whose one model limit (Spark) has a 5h primary and a weekly secondary window, with or
  /// without their lengths.
  private func sparkReply(fiveHour: Int, weekly: Int, hasLengths: Bool = true) -> Data {
    let (short, long) = hasLengths ? ("300", "10080") : ("null", "null")
    let spark =
      #"{"limitId":"codex_bengalfox","limitName":"GPT-5.3-Codex-Spark","#
      + #""primary":{"usedPercent":\#(fiveHour),"windowDurationMins":\#(short),"resetsAt":1790000000},"#
      + #""secondary":{"usedPercent":\#(weekly),"windowDurationMins":\#(long),"resetsAt":1790615711},"planType":"pro"}"#
    let plan = #"{"limitId":"codex","primary":{"usedPercent":4,"windowDurationMins":10080,"resetsAt":1790615711},"secondary":null,"planType":"pro"}"#
    return Data(#"{"id":2,"result":{"rateLimits":\#(plan),"rateLimitsByLimitId":{"codex":\#(plan),"codex_bengalfox":\#(spark)}}}"#.utf8)
  }

  /// ⟲ Review M-2: a model bucket is its FULLER window, with that window's own length. Spark at 5h
  /// 100 % and weekly 20 % binds on the 5h window; its weekly window would read as 80 % room.
  func testModelBucketIsItsFullerWindow() {
    guard case .reading(let reading) = CodexUsageParser.parse(stdout: sparkReply(fiveHour: 100, weekly: 20), observedAt: observed)
    else { return XCTFail("expected a reading") }
    XCTAssertEqual(
      reading.perModel["gpt-5.3-codex-spark"],
      UsageWindow(
        usedPercent: 100, resetsAt: Date(timeIntervalSince1970: 1_790_000_000), windowMinutes: 300, placement: .fiveHour))
  }

  /// A tie keeps the weekly window, so the bucket does not flip between windows on equal numbers.
  func testModelBucketTieKeepsTheWeeklyWindow() {
    guard case .reading(let reading) = CodexUsageParser.parse(stdout: sparkReply(fiveHour: 30, weekly: 30), observedAt: observed)
    else { return XCTFail("expected a reading") }
    XCTAssertEqual(reading.perModel["gpt-5.3-codex-spark"]?.windowMinutes, 10_080)
    XCTAssertEqual(reading.perModel["gpt-5.3-codex-spark"]?.placement, .weekly)
  }

  /// ⟲ Review round 2: a model limit that reports no lengths is still placed — by slot, like the plan
  /// windows — so its 5h and weekly windows never merge in the alerts.
  func testModelBucketWithoutLengthsIsPlacedBySlot() {
    for (fiveHour, weekly, placement) in [(100, 20, UsageWindowPlacement.fiveHour), (10, 30, .weekly)] {
      let stdout = sparkReply(fiveHour: fiveHour, weekly: weekly, hasLengths: false)
      guard case .reading(let reading) = CodexUsageParser.parse(stdout: stdout, observedAt: observed)
      else { return XCTFail("expected a reading") }
      let window = reading.perModel["gpt-5.3-codex-spark"]
      XCTAssertEqual(window?.placement, placement, "\(fiveHour)/\(weekly)")
      XCTAssertNil(window?.windowMinutes, "the length stays unknown")
    }
  }

  func testPlusPlanHasBothWindowsAndNoModelLimits() throws {
    let outcome = CodexUsageParser.parse(stdout: try Fixture.data("synthetic/codex-rate-limits-plus.jsonl"), observedAt: observed)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading") }
    XCTAssertEqual(reading.fiveHour?.usedPercent, 42)
    XCTAssertEqual(reading.weekly?.usedPercent, 61)
    XCTAssertTrue(reading.perModel.isEmpty)
  }

  func testWindowsWithoutALengthFallBackToSlotOrder() {
    let placed = CodexWindowPlacement.place(
      primary: CodexWindowReport(usedPercent: 1, windowMinutes: nil, resetsAt: nil),
      secondary: CodexWindowReport(usedPercent: 2, windowMinutes: nil, resetsAt: nil))
    XCTAssertEqual(placed.fiveHour?.usedPercent, 1)
    XCTAssertEqual(placed.weekly?.usedPercent, 2)
  }

  /// ⟲ Review HIGH-1: `primary` and `secondary` both null is not a reading ("fresh, 0 % used").
  func testReplyWithNoWindowsIsMalformed() {
    let text = #"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#
    XCTAssertEqual(CodexUsageParser.parse(stdout: Data(text.utf8), observedAt: observed), .failure(.malformed))
  }

  func testRPCErrorIsClassified() throws {
    XCTAssertEqual(
      CodexUsageParser.parse(stdout: try Fixture.data("synthetic/codex-rate-limits-error.jsonl"), observedAt: observed),
      .failure(.notSignedIn))
  }

  func testMissingOrMalformedAnswerFailsClosed() {
    for text in ["", #"{"id":1,"result":{}}"#, #"{"id":2,"result":{"rateLimits":null}}"#, "garbage"] {
      XCTAssertEqual(CodexUsageParser.parse(stdout: Data(text.utf8), observedAt: observed), .failure(.malformed), text)
    }
  }

  func testHasAnswerWaitsForTheRateLimitsReply() throws {
    XCTAssertFalse(CodexUsageParser.hasAnswer(in: Data(#"{"id":1,"result":{"userAgent":"a"}}"#.utf8)))
    XCTAssertTrue(CodexUsageParser.hasAnswer(in: try Fixture.data("synthetic/codex-rate-limits-error.jsonl")))
  }

  // MARK: Rollout fallback

  /// ⟲ The rollout reading is dated by its EVENT timestamp (not read time) and marked `.rollout`.
  func testRolloutUsesNewestTokenCountDatedByItsEvent() throws {
    let reading = try XCTUnwrap(CodexRolloutParser.newestReading(in: try Fixture.data("synthetic/codex-rollout.jsonl")))
    XCTAssertEqual(reading.source, .rollout)
    XCTAssertEqual(reading.observedAt, ParsingSupport.isoDate("2026-09-23T20:00:26.534Z"))
    XCTAssertEqual(reading.weekly?.usedPercent, 4, "the newest event with rate limits, not an older one")
    XCTAssertNil(reading.fiveHour, "secondary null + weekly primary → no 5-hour window")
    XCTAssertEqual(reading.plan, "pro")
  }

  func testRolloutEventsWithoutTimestampOrFieldsAreSkipped() {
    let lines = [
      #"{"timestamp":"2026-09-23T19:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":9.0,"window_minutes":300}}}}"#,
      #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":50.0}}}}"#,
      #"{"timestamp":"2026-09-23T19:05:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300}}}}"#,
    ].joined(separator: "\n")
    let reading = CodexRolloutParser.newestReading(in: Data(lines.utf8))
    XCTAssertEqual(reading?.fiveHour?.usedPercent, 9)
    XCTAssertNil(CodexRolloutParser.newestReading(in: Data()))
  }
}
