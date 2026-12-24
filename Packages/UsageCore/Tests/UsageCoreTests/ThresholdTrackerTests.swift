import SessionAllocation
import XCTest
@testable import UsageCore

/// S1.6 — once per threshold per window; re-arms after a reset.
final class ThresholdTrackerTests: XCTestCase {
  private let firstReset = Date(timeIntervalSince1970: 1_790_000_000)

  private func state(
    _ percent: Double, reset: Date?, fresh: Bool = true, observedAt: Date = .distantPast
  ) -> UsageState {
    let reading = UsageReading(
      plan: nil, fiveHour: UsageWindow(usedPercent: percent, resetsAt: reset), weekly: nil,
      observedAt: observedAt, source: .live)
    return fresh ? .fresh(reading) : .stale(reading)
  }

  private func thresholds(_ alerts: [ThresholdAlert]) -> [Int] { alerts.map(\.threshold) }

  /// ⟲ Each threshold fires once per window.
  func testFiresOncePerThresholdPerWindow() {
    var tracker = ThresholdTracker()
    XCTAssertEqual(thresholds(tracker.alerts(for: state(70, reset: firstReset), subscription: .claudePersonal)), [])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(76, reset: firstReset), subscription: .claudePersonal)), [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(80, reset: firstReset), subscription: .claudePersonal)), [])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(91, reset: firstReset), subscription: .claudePersonal)), [90])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(95, reset: firstReset), subscription: .claudePersonal)), [])
  }

  /// ⟲ An alert carries its window's length, so its text can name a model bucket's window (S3 review).
  func testAlertCarriesTheWindowLength() {
    var tracker = ThresholdTracker()
    let reading = UsageReading(
      plan: "pro", fiveHour: nil, weekly: UsageWindow(usedPercent: 10, windowMinutes: 10_080),
      perModel: ["spark": UsageWindow(usedPercent: 91, resetsAt: firstReset, windowMinutes: 300, placement: .fiveHour)],
      observedAt: .distantPast, source: .live)
    let alerts = tracker.alerts(for: .fresh(reading), subscription: .codexPersonal)
    XCTAssertEqual(alerts.map(\.window), [.model("spark", .fiveHour)])
    XCTAssertEqual(alerts.map(\.windowMinutes), [300])
  }

  /// A fresh Codex reading whose Spark bucket shows one placed window.
  private func spark(
    _ percent: Double, placement: UsageWindowPlacement, minutes: Int?, reset: Date
  ) -> UsageState {
    .fresh(
      UsageReading(
        plan: "pro", fiveHour: nil, weekly: UsageWindow(usedPercent: 10, windowMinutes: 10_080),
        perModel: [
          "spark": UsageWindow(usedPercent: percent, resetsAt: reset, windowMinutes: minutes, placement: placement)
        ],
        observedAt: .distantPast, source: .live))
  }

  /// ⟲ A model bucket is its fuller window (review M-2), so it can switch between its 5h and weekly
  /// windows. Each window keeps its own record: switching back never re-alerts a window that fired.
  func testModelBucketSwitchingWindowsNeverReAlertsAWindow() {
    var tracker = ThresholdTracker()
    let weeklyReset = firstReset.addingTimeInterval(5 * 86_400)
    let weekly = spark(78, placement: .weekly, minutes: 10_080, reset: weeklyReset)
    XCTAssertEqual(thresholds(tracker.alerts(for: weekly, subscription: .codexPersonal)), [75])
    XCTAssertEqual(
      thresholds(
        tracker.alerts(for: spark(80, placement: .fiveHour, minutes: 300, reset: firstReset), subscription: .codexPersonal)),
      [75], "the 5h window is a window of its own")
    XCTAssertEqual(thresholds(tracker.alerts(for: weekly, subscription: .codexPersonal)), [], "the weekly window already fired")
  }

  /// ⟲ Review round 2: a bucket's windows are told apart by placement, not length — with no length
  /// reported, the 5h and weekly windows still keep separate records.
  func testModelWindowsWithoutALengthStayApartByPlacement() {
    var tracker = ThresholdTracker()
    let weeklyReset = firstReset.addingTimeInterval(5 * 86_400)
    let weekly = spark(78, placement: .weekly, minutes: nil, reset: weeklyReset)
    XCTAssertEqual(thresholds(tracker.alerts(for: weekly, subscription: .codexPersonal)), [75])
    XCTAssertEqual(
      thresholds(
        tracker.alerts(for: spark(80, placement: .fiveHour, minutes: nil, reset: firstReset), subscription: .codexPersonal)),
      [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: weekly, subscription: .codexPersonal)), [], "the weekly window already fired")
  }

  /// ⟲ A new window (new reset time) re-arms every threshold.
  func testReArmsAfterReset() {
    var tracker = ThresholdTracker()
    _ = tracker.alerts(for: state(92, reset: firstReset), subscription: .claudePersonal)
    let nextReset = firstReset.addingTimeInterval(5 * 3_600)
    XCTAssertEqual(thresholds(tracker.alerts(for: state(93, reset: nextReset), subscription: .claudePersonal)), [90])
  }

  /// ⟲ S0 finding 3: the same window's reset jitters across a minute boundary between fetches
  /// (19:59:59.71 vs 20:00:00.29). It is still one window: no second alert.
  func testResetJitterAcrossTheMinuteIsTheSameWindow() throws {
    var tracker = ThresholdTracker()
    let early = try XCTUnwrap(ParsingSupport.isoDate("2026-09-28T19:59:59.711474+00:00"))
    let late = try XCTUnwrap(ParsingSupport.isoDate("2026-09-28T20:00:00.290000+00:00"))
    XCTAssertEqual(thresholds(tracker.alerts(for: state(80, reset: early), subscription: .claudePersonal)), [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(81, reset: late), subscription: .claudePersonal)), [])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(82, reset: early), subscription: .claudePersonal)), [])
  }

  /// ⟲ Review LOW-3: jitter across :30 (19:59:29.9 vs 19:59:30.3) is still one window. Rounding
  /// to the minute split it in two; resets under 60 s apart are the same window.
  func testResetJitterAcrossTheHalfMinuteIsTheSameWindow() throws {
    var tracker = ThresholdTracker()
    let early = try XCTUnwrap(ParsingSupport.isoDate("2026-09-28T19:59:29.900000+00:00"))
    let late = try XCTUnwrap(ParsingSupport.isoDate("2026-09-28T19:59:30.300000+00:00"))
    XCTAssertEqual(thresholds(tracker.alerts(for: state(80, reset: early), subscription: .claudePersonal)), [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(81, reset: late), subscription: .claudePersonal)), [])
  }

  /// ⟲ Review LOW-4: a dip below the line inside a known window does not re-arm (76 → 74 → 76 is
  /// one alert). Only a new reset time re-arms.
  func testDipInsideAKnownWindowDoesNotReArm() {
    var tracker = ThresholdTracker()
    XCTAssertEqual(thresholds(tracker.alerts(for: state(76, reset: firstReset), subscription: .claudePersonal)), [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(74, reset: firstReset), subscription: .claudePersonal)), [])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(76, reset: firstReset), subscription: .claudePersonal)), [])
  }

  /// ⟲ Re-review LOW-2: Claude sends `resets_at: null` on real buckets. While the anchored reset
  /// has not passed, flipping null ↔ known above the line is the same window: one alert.
  func testNullResetFlipAboveTheLineFiresOnce() {
    var tracker = ThresholdTracker()
    let before = firstReset.addingTimeInterval(-3_600)
    let fire = { (percent: Double, reset: Date?) in
      self.thresholds(tracker.alerts(for: self.state(percent, reset: reset, observedAt: before), subscription: .claudePersonal))
    }
    XCTAssertEqual(fire(80, firstReset), [75])
    XCTAssertEqual(fire(81, nil), [])
    XCTAssertEqual(fire(82, firstReset), [])
    XCTAssertEqual(fire(83, nil), [])
  }

  /// ⟲ Final re-review (a): once the anchored reset has passed, a null reset is a new, unknown
  /// window — 80 % at reset R, then 80 % with a null reset after R alerts again (no dip needed).
  func testAnchorExpiresAfterItsReset() {
    var tracker = ThresholdTracker()
    let before = firstReset.addingTimeInterval(-3_600)
    let after = firstReset.addingTimeInterval(60)
    XCTAssertEqual(
      thresholds(tracker.alerts(for: state(80, reset: firstReset, observedAt: before), subscription: .claudePersonal)), [75])
    XCTAssertEqual(
      thresholds(tracker.alerts(for: state(80, reset: nil, observedAt: after), subscription: .claudePersonal)), [75])
  }

  /// ⟲ Final re-review (b): the reviewer's rollover — 80 % at R, then null-reset readings at 0 %,
  /// 40 %, 80 %. The dip with a null reset re-arms, so 80 % alerts again.
  func testRolloverWithNullResetsFiresAgain() {
    var tracker = ThresholdTracker()
    let before = firstReset.addingTimeInterval(-3_600)
    XCTAssertEqual(
      thresholds(tracker.alerts(for: state(80, reset: firstReset, observedAt: before), subscription: .claudePersonal)), [75])
    // Observed before R + grace on purpose: the dip alone must re-arm, whatever the clock says.
    for percent in [0.0, 40] {
      XCTAssertEqual(tracker.alerts(for: state(percent, reset: nil, observedAt: before), subscription: .claudePersonal), [])
    }
    XCTAssertEqual(
      thresholds(tracker.alerts(for: state(80, reset: nil, observedAt: before), subscription: .claudePersonal)), [75])
  }

  func testDroppingBelowReArmsWhenNoResetTimeIsKnown() {
    var tracker = ThresholdTracker()
    XCTAssertEqual(thresholds(tracker.alerts(for: state(80, reset: nil), subscription: .codexPersonal)), [75])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(81, reset: nil), subscription: .codexPersonal)), [])
    _ = tracker.alerts(for: state(3, reset: nil), subscription: .codexPersonal)
    XCTAssertEqual(thresholds(tracker.alerts(for: state(78, reset: nil), subscription: .codexPersonal)), [75])
  }

  func testJumpPastBothThresholdsFiresOnlyTheHighestOnce() {
    var tracker = ThresholdTracker()
    XCTAssertEqual(thresholds(tracker.alerts(for: state(95, reset: firstReset), subscription: .claudePersonal)), [90])
    XCTAssertEqual(thresholds(tracker.alerts(for: state(96, reset: firstReset), subscription: .claudePersonal)), [])
  }

  func testStaleReadingsNeverAlert() {
    var tracker = ThresholdTracker()
    XCTAssertEqual(tracker.alerts(for: state(99, reset: firstReset, fresh: false), subscription: .claudePersonal), [])
  }

  func testAccountsAndWindowsAreTrackedSeparately() {
    var tracker = ThresholdTracker()
    _ = tracker.alerts(for: state(80, reset: firstReset), subscription: .claudePersonal)
    let other = tracker.alerts(for: state(80, reset: firstReset), subscription: .claudeWork)
    XCTAssertEqual(other.map(\.subscription), [.claudeWork])
    let model = UsageReading(
      plan: nil, fiveHour: nil, weekly: nil,
      perModel: ["opus": UsageWindow(usedPercent: 91, resetsAt: firstReset, placement: .weekly)],
      observedAt: .distantPast, source: .live)
    XCTAssertEqual(
      tracker.alerts(for: .fresh(model), subscription: .claudePersonal).map(\.window), [.model("opus", .weekly)])
  }
}
