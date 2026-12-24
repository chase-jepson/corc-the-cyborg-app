import SessionAllocation
import XCTest
@testable import UsageCore

/// S3.1 — one sidebar row per account: its windows, colours, hover detail, and every honesty state.
final class UsageRowModelTests: XCTestCase {
  /// 2026-09-28T19:22:00Z, just after S0's live captures.
  private let now = Date(timeIntervalSince1970: 1_790_623_320)
  private let utc = TimeZone(identifier: "UTC")!

  private func row(_ state: UsageState, _ subscription: Subscription = .claudePersonal, refreshing: Bool = false)
    -> UsageRowModel
  {
    let account = AccountUsage(
      subscription: subscription, state: state,
      quota: QuotaFactsMapper.map(state, subscription: subscription, now: now), isRefreshing: refreshing)
    return UsageRowModel(account: account, now: now, timeZone: utc)
  }

  private func reading(
    fiveHour: UsageWindow? = UsageWindow(usedPercent: 42, resetsAt: nil),
    weekly: UsageWindow? = UsageWindow(usedPercent: 61, resetsAt: nil),
    perModel: [String: UsageWindow] = [:], plan: String? = "max"
  ) -> UsageReading {
    UsageReading(
      plan: plan, fiveHour: fiveHour, weekly: weekly, perModel: perModel,
      observedAt: now.addingTimeInterval(-60), source: .live)
  }

  private func cells(_ row: UsageRowModel) -> [UsageWindowCell] {
    guard case .windows(let cells) = row.content else { return [] }
    return cells
  }

  // MARK: This Mac's two accounts, from S0's real captures

  /// ⟲ Claude Max: a 5h and a weekly bar; Fable's model-scoped weekly bucket only on hover.
  func testClaudeMaxRowFromLiveCapture() throws {
    let outcome = ClaudeUsageParser.parse(
      stdout: try Fixture.streamLine("claude/get-usage-max-live.json"), observedAt: now)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    let row = row(.fresh(reading))

    XCTAssertEqual(row.summary, "Claude · Personal   5h 5% (37m)   Week 13% (1d23h)")
    XCTAssertEqual(cells(row).map(\.label), ["5h", "Week"])
    XCTAssertEqual(row.detail, ["Plan: Max", "Fable weekly 0% (1d23h)", "updated 19:21"])
    XCTAssertNil(row.note)
    XCTAssertFalse(row.isStale)
  }

  /// ⟲ Codex Pro has a weekly window only: one weekly bar, never a blank or 0 % 5h bar.
  func testCodexProShowsOnlyItsWeeklyWindow() throws {
    let outcome = CodexUsageParser.parse(
      stdout: try Fixture.streamLine("codex/rate-limits-read-pro.json"), observedAt: now)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    let row = row(.fresh(reading), .codexPersonal)

    XCTAssertEqual(cells(row).map(\.label), ["Week"])
    XCTAssertEqual(row.summary, "Codex · Personal   Week 0% (5d20h)")
    XCTAssertEqual(row.detail, ["Plan: Pro", "updated 19:21"], "arrived 19:22; may be a 60 s old snapshot")
  }

  /// ⟲ A Codex model limit may report no length (`windowDurationMins: null`); it is placed as short
  /// by its slot. Hover and alert both name it neutrally ("Spark limit"), never "weekly".
  func testCodexModelLimitOfUnknownLengthIsNamedNeutrally() {
    let reset = Int(now.addingTimeInterval(6_660).timeIntervalSince1970)
    let weekly = #"{"usedPercent":4,"windowDurationMins":10080,"resetsAt":1790700000}"#
    let spark = #"{"usedPercent":91,"windowDurationMins":null,"resetsAt":\#(reset)}"#
    let line = #"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":\#(weekly),"secondary":null,"planType":"pro"},"#
      + #""rateLimitsByLimitId":{"codex_spark":{"limitId":"codex_spark","limitName":"Spark","primary":\#(spark),"#
      + #""secondary":null,"planType":"pro"}}}}"# + "\n"
    let outcome = CodexUsageParser.parse(stdout: Data(line.utf8), observedAt: now)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    XCTAssertNotNil(reading.perModel["spark"])
    XCTAssertNil(reading.perModel["spark"]?.windowMinutes, "the length stays unknown")

    XCTAssertEqual(row(.fresh(reading), .codexPersonal).detail, ["Plan: Pro", "Spark limit 91% (1h51m)", "updated 19:21"])
    var tracker = ThresholdTracker()
    var gate = UsageAlertGate()
    let bodies = tracker.alerts(for: .fresh(reading), subscription: .codexPersonal)
      .compactMap { gate.admit($0, isOptedIn: true, now: now)?.body }
    XCTAssertEqual(bodies, ["Spark limit: 91% used"])
  }

  // MARK: Windows and colours

  /// ⟲ The missing window is decided by `MappedQuota`'s flags: a reading with no 5h window shows none.
  func testMissingFiveHourWindowIsOmittedNotZero() {
    let row = row(.fresh(reading(fiveHour: nil)))
    XCTAssertEqual(cells(row).map(\.label), ["Week"])
    XCTAssertFalse(row.summary.contains("5h"))
  }

  /// ⟲ Amber at 75 %, red at 90 %, per window.
  func testBarTintFollowsThresholds() {
    let row = row(
      .fresh(reading(fiveHour: UsageWindow(usedPercent: 76), weekly: UsageWindow(usedPercent: 93))))
    XCTAssertEqual(cells(row).map(\.tint), [.warning, .critical])
    XCTAssertEqual(cells(row).map(\.fraction), [0.76, 0.93])
    let calm = self.row(.fresh(reading(fiveHour: UsageWindow(usedPercent: 10), weekly: UsageWindow(usedPercent: 74))))
    XCTAssertEqual(cells(calm).map(\.tint), [.normal, .normal])
  }

  /// A window with no reset time shows its percent without a countdown.
  func testWindowWithoutResetHasNoCountdown() {
    let row = row(.fresh(reading()))
    XCTAssertEqual(cells(row).map(\.valueText), ["42%", "61%"])
    XCTAssertEqual(row.summary, "Claude · Personal   5h 42%   Week 61%")
  }

  // MARK: Honesty states

  /// ⟲ Stale: numbers greyed (muted, even when over a threshold) and "as of <time>".
  func testStaleIsMutedWithAsOfNote() {
    let row = row(.stale(reading(fiveHour: UsageWindow(usedPercent: 95))))
    XCTAssertTrue(row.isStale)
    XCTAssertEqual(row.note, "as of 19:20")
    XCTAssertEqual(cells(row).map(\.tint), [.muted, .muted])
    XCTAssertEqual(row.summary, "Claude · Personal   5h 95%   Week 61%   as of 19:20")
  }

  /// ⟲ The "as of" time is the provider's own fetch time when it reports one (a cached snapshot).
  func testStaleNoteUsesProviderFetchTime() {
    let stale = UsageReading(
      plan: "max", fiveHour: UsageWindow(usedPercent: 5), weekly: UsageWindow(usedPercent: 13),
      observedAt: now.addingTimeInterval(-600), dataAsOf: now.addingTimeInterval(-900), source: .live)
    XCTAssertEqual(row(.stale(stale)).note, "as of 19:07")
  }

  /// ⟲ The shown time follows the classifier's age rule: a live answer with no fetch time of its own
  /// may be a snapshot up to the TTL old, so it reads that much older; a rollout event is dated by
  /// its own timestamp.
  func testShownTimeFollowsTheFreshnessAgeRule() {
    let arrived = now.addingTimeInterval(-60)  // 19:21:00
    func stale(_ source: UsageSource) -> UsageRowModel {
      row(
        .stale(
          UsageReading(
            plan: nil, fiveHour: nil, weekly: UsageWindow(usedPercent: 10), observedAt: arrived, source: source)))
    }
    XCTAssertEqual(stale(.live).note, "as of 19:20")
    XCTAssertEqual(stale(.fallbackSnapshot).note, "as of 19:20")
    XCTAssertEqual(stale(.rollout).note, "as of 19:21")
  }

  /// ⟲ Unavailable: the reason, and no numbers anywhere in the row.
  func testUnavailableHidesNumbers() {
    let row = row(.unavailable(reason: "no answer"))
    XCTAssertEqual(row.content, .message("Usage unavailable — no answer"))
    XCTAssertEqual(row.detail, [])
    XCTAssertFalse(row.summary.contains("%"))
  }

  /// ⟲ The first probe after "Show usage" is still running: that is not a failure, so the row says
  /// it is checking. With no probe running, "no reading yet" stays an honest "unavailable".
  func testFirstProbeRunningSaysCheckingNotUnavailable() {
    let noReading = UsageState.unavailable(reason: FreshnessClassifier.noReadingReason)
    XCTAssertEqual(row(noReading, refreshing: true).content, .message("Checking usage…"))
    XCTAssertEqual(row(noReading).content, .message("Usage unavailable — no reading yet"))
    XCTAssertEqual(
      row(.unavailable(reason: "no answer"), refreshing: true).content, .message("Usage unavailable — no answer"))
  }

  /// ⟲ Unsupported: the owner-approved wording, never "unavailable".
  func testUnsupportedWording() {
    XCTAssertEqual(row(.unsupported).content, .message("Usage not available for this plan"))
  }

  /// Off: no numbers (the section shows "Show usage" instead of rows).
  func testOffShowsNoNumbers() {
    let row = row(.off)
    XCTAssertEqual(cells(row), [])
    XCTAssertFalse(row.summary.contains("%"))
  }

  /// The row carries the account's busy flag for its spinner.
  func testRefreshingFlagPassesThrough() {
    XCTAssertTrue(row(.unavailable(reason: "no reading yet"), refreshing: true).isRefreshing)
    XCTAssertFalse(row(.unsupported).isRefreshing)
  }
}
