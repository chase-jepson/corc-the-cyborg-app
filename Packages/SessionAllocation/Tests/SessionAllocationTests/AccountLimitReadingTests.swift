import XCTest
@testable import SessionAllocation

/// The public per-account limit read (step 6 I0, for Corc's answers): one account's own exact reading,
/// judged on the plan's windows exactly as `providersAtLimit` judges each account.
final class AccountLimitReadingTests: XCTestCase {
  private func quota(
    fiveHour: Double? = 0, weekly: Double = 0, perModel: [String: Double] = [:],
    freshness: QuotaFreshness = .exact
  ) -> LaunchQuota {
    let facts = QuotaFacts(
      subscription: .claudePersonal, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly,
      perModelFraction: perModel, freshness: freshness)
    return LaunchQuota(facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: true)
  }

  private func reading(_ quota: LaunchQuota?, isUsageOn: Bool = true) -> AccountLimitReading {
    LaunchAdvisor().limitReading(of: quota, isUsageOn: isUsageOn)
  }

  /// ⟲ A full plan window (5-hour or weekly) is at the limit; a window short of full is below it.
  func testAFullPlanWindowIsAtTheLimit() {
    XCTAssertEqual(reading(quota(fiveHour: 1.0, weekly: 0.4)), .atLimit)
    XCTAssertEqual(reading(quota(fiveHour: nil, weekly: 1.0)), .atLimit)
    XCTAssertEqual(reading(quota(fiveHour: 0.99, weekly: 0.99)), .belowLimit)
    XCTAssertEqual(reading(quota(fiveHour: 0, weekly: 0)), .belowLimit)
  }

  /// ⟲ Usage off, no reading, or a reading that is not exact says nothing about the limit.
  func testNoExactReadingIsUnknown() {
    XCTAssertEqual(reading(quota(fiveHour: 1.0), isUsageOn: false), .unknown)
    XCTAssertEqual(reading(nil), .unknown)
    XCTAssertEqual(reading(quota(fiveHour: 1.0, freshness: .stale)), .unknown)
    XCTAssertEqual(reading(quota(fiveHour: 1.0, freshness: .unknown)), .unknown)
    XCTAssertEqual(reading(quota(fiveHour: .nan)), .unknown, "a NaN fraction is no number")
  }

  /// A full model bucket is not the plan's limit.
  func testAFullModelBucketIsNotThePlansLimit() {
    XCTAssertEqual(reading(quota(perModel: ["fable": 1.0])), .belowLimit)
  }

  /// `providersAtLimit` and the public read are one judgment: a provider is at its limit exactly when
  /// every one of its accounts reads `.atLimit`.
  func testProvidersAtLimitAgreesWithTheReadPerAccount() {
    let full = quota(fiveHour: 1.0)
    let room = quota(weekly: 0.2)
    let accounts: [Subscription] = [.codexPersonal, .codexWork]
    let both = LaunchAdvisor().providersAtLimit(
      accounts: accounts, quotas: [.codexPersonal: full, .codexWork: full], isUsageOn: true)
    let one = LaunchAdvisor().providersAtLimit(
      accounts: accounts, quotas: [.codexPersonal: full, .codexWork: room], isUsageOn: true)
    XCTAssertEqual(both, [.codex])
    XCTAssertEqual(one, [])
    XCTAssertEqual([full, full].map { reading($0) }, [.atLimit, .atLimit])
    XCTAssertEqual([full, room].map { reading($0) }, [.atLimit, .belowLimit])
  }
}
