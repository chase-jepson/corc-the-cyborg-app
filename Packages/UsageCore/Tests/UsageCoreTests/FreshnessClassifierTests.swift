import XCTest
@testable import UsageCore

/// S1.4 — fresh / stale / unavailable boundaries (A5; S0 findings 1 and 2).
/// Fresh limit = 2 polls + snapshot TTL = 600 + 60 = 660 s of data age.
final class FreshnessClassifierTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)
  private let policy = FreshnessPolicy(pollInterval: 300, snapshotTTL: 60, unavailableAfter: 3_600)

  private func reading(
    ageMinutes: Double, source: UsageSource = .live, asOfMinutes: Double? = nil
  ) -> UsageReading {
    UsageReading(
      plan: "max", fiveHour: UsageWindow(usedPercent: 10), weekly: UsageWindow(usedPercent: 20),
      observedAt: now.addingTimeInterval(-ageMinutes * 60),
      dataAsOf: asOfMinutes.map { now.addingTimeInterval(-$0 * 60) }, source: source)
  }

  private func classify(_ outcome: ProbeOutcome?, enabled: Bool = true) -> UsageState {
    FreshnessClassifier.classify(isEnabled: enabled, lastOutcome: outcome, now: now, policy: policy)
  }

  func testRecentLiveReadingIsFresh() {
    let recent = reading(ageMinutes: 1)
    XCTAssertEqual(classify(.reading(recent)), .fresh(recent))
  }

  /// ⟲ Stale is never current: a 13-minute-old reading is stale.
  func testThirteenMinuteOldReadingIsStale() {
    let old = reading(ageMinutes: 13)
    XCTAssertEqual(classify(.reading(old)), .stale(old))
  }

  /// ⟲ A5: with no age field, the 60 s snapshot TTL is added: 10.5 min + 60 s = 690 s > 660 s → stale;
  /// 9.5 min + 60 s = 630 s → fresh.
  func testSnapshotTTLCountsWhenNoAgeFieldIsPresent() {
    let borderline = reading(ageMinutes: 10.5)
    XCTAssertEqual(classify(.reading(borderline)), .stale(borderline))
    let inside = reading(ageMinutes: 9.5)
    XCTAssertEqual(classify(.reading(inside)), .fresh(inside))
  }

  /// ⟲ S0 finding 2: `as_of` decides the age. Just received, but the data is 11.5 min old
  /// (690 s > 660 s) → stale; received 10.5 min ago with data only 10 min old (600 s) → fresh.
  func testServerAsOfDecidesTheAge() {
    let oldData = reading(ageMinutes: 0, asOfMinutes: 11.5)
    XCTAssertEqual(classify(.reading(oldData)), .stale(oldData))
    let newData = reading(ageMinutes: 10.5, asOfMinutes: 10)
    XCTAssertEqual(classify(.reading(newData)), .fresh(newData))
  }

  /// ⟲ Review MEDIUM-2: an `as_of` later than arrival (clock skew) never makes data younger than
  /// its arrival. Arrived 50 min ago with as_of 45 min after that → stale; at 61 min → hidden.
  func testFutureAsOfDoesNotKeepOldDataFresh() {
    let skewed = reading(ageMinutes: 50, asOfMinutes: 5)
    XCTAssertEqual(classify(.reading(skewed)), .stale(skewed))
    let older = reading(ageMinutes: 61, asOfMinutes: 16)
    XCTAssertEqual(classify(.reading(older)), .unavailable(reason: FreshnessClassifier.tooOldReason))
  }

  /// ⟲ S0 finding 1: the failure fallback (old snapshot replayed as success) is never fresh.
  func testFallbackSnapshotIsNeverFresh() {
    let replayed = reading(ageMinutes: 0, source: .fallbackSnapshot, asOfMinutes: 1)
    XCTAssertEqual(classify(.reading(replayed)), .stale(replayed))
  }

  /// ⟲ A6: a rollout reading is never fresh, however recent.
  func testRolloutReadingIsNeverFresh() {
    let rollout = reading(ageMinutes: 0, source: .rollout)
    XCTAssertEqual(classify(.reading(rollout)), .stale(rollout))
  }

  /// ⟲ Failure hides numbers: past the cutoff the state carries no percentages.
  func testOlderThanAnHourIsUnavailableWithNoNumbers() {
    let state = classify(.reading(reading(ageMinutes: 60)))
    XCTAssertEqual(state, .unavailable(reason: FreshnessClassifier.tooOldReason))
    XCTAssertNil(state.displayableReading)
    XCTAssertNil(classify(.reading(reading(ageMinutes: 61, source: .rollout))).displayableReading)
    XCTAssertNil(classify(.reading(reading(ageMinutes: 0, source: .fallbackSnapshot, asOfMinutes: 61))).displayableReading)
  }

  func testFailureIsUnavailableWithItsReason() {
    XCTAssertEqual(classify(.failure(.notSignedIn)), .unavailable(reason: "not signed in"))
    XCTAssertEqual(classify(.failure(.usageUnreadable)), .unavailable(reason: "usage unreadable"))
    XCTAssertEqual(classify(.failure(.timedOut)), .unavailable(reason: "no answer"))
  }

  func testOffUnsupportedAndNoReading() {
    XCTAssertEqual(classify(.reading(reading(ageMinutes: 1)), enabled: false), .off)
    XCTAssertEqual(classify(.unsupported), .unsupported)
    XCTAssertEqual(classify(nil), .unavailable(reason: FreshnessClassifier.noReadingReason))
  }

  /// ⟲ One rule for "how old are these numbers", shared by the classifier and the sidebar's "as of":
  /// the provider's own fetch time (never after arrival), else arrival minus the snapshot TTL for a
  /// CLI answer, else a rollout event's own time.
  func testDataTimeIsTheOneAgeRule() {
    let arrived = now.addingTimeInterval(-120)
    XCTAssertEqual(policy.dataTime(of: reading(ageMinutes: 2)), arrived.addingTimeInterval(-60))
    XCTAssertEqual(policy.dataTime(of: reading(ageMinutes: 2, source: .rollout)), arrived)
    XCTAssertEqual(policy.dataTime(of: reading(ageMinutes: 2, asOfMinutes: 5)), now.addingTimeInterval(-300))
    XCTAssertEqual(policy.dataTime(of: reading(ageMinutes: 2, asOfMinutes: -5)), arrived)
    for source in [UsageSource.live, .fallbackSnapshot, .rollout] {
      let sample = reading(ageMinutes: 7, source: source)
      XCTAssertEqual(
        FreshnessClassifier.dataAge(of: sample, now: now, policy: policy),
        now.timeIntervalSince(policy.dataTime(of: sample)))
    }
  }

  func testMeasuredSnapshotTTLIsTheDefault() {
    XCTAssertEqual(FreshnessPolicy().snapshotTTL, 60)
    XCTAssertEqual(FreshnessPolicy().freshLimit, 660)
  }
}
