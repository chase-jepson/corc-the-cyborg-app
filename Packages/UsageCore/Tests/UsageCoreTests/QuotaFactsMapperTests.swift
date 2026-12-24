import SessionAllocation
import XCTest
@testable import UsageCore

/// S1.7 — `UsageState` → `QuotaFacts`, including a plan with no 5-hour window.
final class QuotaFactsMapperTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)
  private let reset = Date(timeIntervalSince1970: 1_790_100_000)

  private func reading(fiveHour: Double?, weekly: Double) -> UsageReading {
    UsageReading(
      plan: "max",
      fiveHour: fiveHour.map { UsageWindow(usedPercent: $0, resetsAt: reset) },
      weekly: UsageWindow(usedPercent: weekly, resetsAt: reset.addingTimeInterval(60)),
      perModel: ["opus": UsageWindow(usedPercent: 92)],
      observedAt: now.addingTimeInterval(-30), source: .live)
  }

  func testFreshMapsToExactFractions() {
    let mapped = QuotaFactsMapper.map(.fresh(reading(fiveHour: 42, weekly: 61)), subscription: .claudePersonal, now: now)
    XCTAssertEqual(mapped.facts.freshness, .exact)
    XCTAssertEqual(mapped.facts.fiveHourFraction, 0.42, accuracy: 1e-9)
    XCTAssertEqual(mapped.facts.weeklyFraction, 0.61, accuracy: 1e-9)
    XCTAssertEqual(mapped.facts.perModelFraction["opus"] ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(mapped.facts.resets, QuotaResets(fiveHourReset: reset, weeklyReset: reset.addingTimeInterval(60)))
    XCTAssertEqual(mapped.facts.observedAt, now.addingTimeInterval(-30))
    XCTAssertEqual(mapped.facts.subscription, .claudePersonal)
    XCTAssertTrue(mapped.hasFiveHourWindow)
    XCTAssertTrue(mapped.hasWeeklyWindow)
  }

  /// ⟲ Freshness ladder: stale → .stale, everything without numbers → .unknown.
  func testStateToFreshness() {
    let stale = QuotaFactsMapper.map(.stale(reading(fiveHour: 1, weekly: 1)), subscription: .codexPersonal, now: now)
    XCTAssertEqual(stale.facts.freshness, .stale)
    for state: UsageState in [.off, .unsupported, .unavailable(reason: "no answer")] {
      let mapped = QuotaFactsMapper.map(state, subscription: .codexPersonal, now: now)
      XCTAssertEqual(mapped.facts.freshness, .unknown, "\(state)")
      XCTAssertEqual(mapped.facts.fiveHourFraction, 0)
      XCTAssertEqual(mapped.facts.weeklyFraction, 0)
    }
  }

  /// ⟲ No 5-hour window (Codex Pro) → 0 fraction, flagged, so it reads as "no limit".
  func testMissingFiveHourWindowIsZeroAndFlagged() {
    let mapped = QuotaFactsMapper.map(.fresh(reading(fiveHour: nil, weekly: 4)), subscription: .codexPersonal, now: now)
    XCTAssertEqual(mapped.facts.fiveHourFraction, 0)
    XCTAssertFalse(mapped.hasFiveHourWindow)
    XCTAssertNil(mapped.facts.resets.fiveHourReset)
    XCTAssertEqual(mapped.facts.weeklyFraction, 0.04, accuracy: 1e-9)
  }

  /// ⟲ Review HIGH-1: a missing weekly window is unknown, never "exact 0 % used" — the allocator
  /// must not read it as headroom.
  func testMissingWeeklyWindowIsNeverExactZero() {
    let noWeekly = UsageReading(
      plan: "max", fiveHour: UsageWindow(usedPercent: 10), weekly: nil, observedAt: now, source: .live)
    let mapped = QuotaFactsMapper.map(.fresh(noWeekly), subscription: .claudePersonal, now: now)
    XCTAssertEqual(mapped.facts.freshness, .unknown)
    XCTAssertFalse(mapped.hasWeeklyWindow)
    XCTAssertTrue(mapped.hasFiveHourWindow)
  }

  func testFractionsAreClamped() {
    XCTAssertEqual(QuotaFactsMapper.fraction(UsageWindow(usedPercent: 130)), 1)
    XCTAssertEqual(QuotaFactsMapper.fraction(UsageWindow(usedPercent: -5)), 0)
  }

  /// ⟲ Review L-1: a NaN or infinite percent is no number. The account maps to unknown — clamping read
  /// +inf as "at limit" and −inf as "0 % used" — and no non-finite fraction reaches the facts.
  func testNonFinitePercentsMapToUnknown() {
    for bad in [Double.nan, .infinity, -.infinity] {
      let readings = [
        UsageReading(
          plan: nil, fiveHour: UsageWindow(usedPercent: bad), weekly: UsageWindow(usedPercent: 20), observedAt: now,
          source: .live),
        UsageReading(
          plan: nil, fiveHour: UsageWindow(usedPercent: 10), weekly: UsageWindow(usedPercent: bad), observedAt: now,
          source: .live),
        UsageReading(
          plan: nil, fiveHour: nil, weekly: UsageWindow(usedPercent: 20), perModel: ["spark": UsageWindow(usedPercent: bad)],
          observedAt: now, source: .live),
      ]
      for reading in readings {
        let facts = QuotaFactsMapper.map(.fresh(reading), subscription: .codexPersonal, now: now).facts
        XCTAssertEqual(facts.freshness, .unknown, "\(bad)")
        let fractions = [facts.fiveHourFraction, facts.weeklyFraction] + Array(facts.perModelFraction.values)
        XCTAssertTrue(fractions.allSatisfy(\.isFinite), "\(bad): \(fractions)")
      }
    }
  }

  /// The mapper and launch advice agree: an infinite weekly percent reads "usage unknown", not "at limit".
  func testNonFinitePercentReadsUnknownInLaunchAdvice() {
    let reading = UsageReading(
      plan: nil, fiveHour: UsageWindow(usedPercent: 10), weekly: UsageWindow(usedPercent: .infinity), observedAt: now,
      source: .live)
    let quota = QuotaFactsMapper.map(.fresh(reading), subscription: .claudePersonal, now: now).launchQuota
    let advice = LaunchAdvisor().advise(
      provider: .claude, accounts: [.claudePersonal], currentPick: .personal, model: "haiku",
      quotas: [.claudePersonal: quota], isUsageOn: true)
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage unknown")
  }

  /// ⟲ Review L-2: launch advice takes each model bucket's window name from the mapped quota. On S0's
  /// live Claude capture, the Fable bucket is weekly.
  func testLaunchQuotaNamesClaudeModelBucketsWeekly() throws {
    let outcome = ClaudeUsageParser.parse(stdout: try Fixture.streamLine("claude/get-usage-max-live.json"), observedAt: now)
    guard case .reading(let reading) = outcome else { return XCTFail("expected a reading, got \(outcome)") }
    let quota = QuotaFactsMapper.map(.fresh(reading), subscription: .claudePersonal, now: now).launchQuota
    XCTAssertEqual(quota.modelBucketWindows, ["fable": "weekly"])
    XCTAssertEqual(Set(quota.modelBucketWindows.keys), Set(quota.facts.perModelFraction.keys))
  }

  /// ⟲ The launch quota carries the mapped facts and window flags, and names only buckets whose length
  /// the provider reported.
  func testLaunchQuotaCarriesTheMappedFactsAndWindowNames() {
    let reading = UsageReading(
      plan: "pro", fiveHour: nil, weekly: UsageWindow(usedPercent: 20, windowMinutes: 10_080),
      perModel: ["spark": UsageWindow(usedPercent: 100, windowMinutes: 300), "mystery": UsageWindow(usedPercent: 5)],
      observedAt: now, source: .live)
    let mapped = QuotaFactsMapper.map(.fresh(reading), subscription: .codexPersonal, now: now)
    XCTAssertEqual(
      mapped.launchQuota,
      LaunchQuota(facts: mapped.facts, hasFiveHourWindow: false, hasWeeklyWindow: true, modelBucketWindows: ["spark": "5h"]))
  }

  func testActiveSessionIsCarried() {
    let mapped = QuotaFactsMapper.map(.off, subscription: .claudeWork, now: now, hasActiveSession: true)
    XCTAssertTrue(mapped.facts.hasActiveSession)
  }
}
