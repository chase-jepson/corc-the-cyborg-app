import XCTest
@testable import SessionAllocation

/// Chase's R12 (2026-10-02): the ask hides "Use <other>" while the other provider is at its usage
/// limit. A provider is at its limit only when EVERY account it has on this Mac is known, from exact
/// usage, to be at 100 % of a plan window. With usage off the limit is unknown, so nothing is hidden.
final class ProvidersAtLimitTests: XCTestCase {
  private func quota(
    _ sub: Subscription, fiveHour: Double? = 0, weekly: Double = 0, perModel: [String: Double] = [:],
    freshness: QuotaFreshness = .exact
  ) -> (Subscription, LaunchQuota) {
    let facts = QuotaFacts(
      subscription: sub, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly, perModelFraction: perModel,
      freshness: freshness)
    return (sub, LaunchQuota(facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: true))
  }

  private func atLimit(
    _ quotas: [(Subscription, LaunchQuota)], accounts: [Subscription] = [.claudePersonal, .codexPersonal],
    isUsageOn: Bool = true
  ) -> Set<Provider> {
    LaunchAdvisor().providersAtLimit(
      accounts: accounts, quotas: Dictionary(uniqueKeysWithValues: quotas), isUsageOn: isUsageOn)
  }

  /// ⟲ An account at 100 % of its 5-hour or weekly window puts its provider at its limit.
  func testAFullPlanWindowIsAtTheLimit() {
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0, weekly: 0.4)]), [.codex])
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: nil, weekly: 1.0)]), [.codex])
    XCTAssertEqual(atLimit([quota(.claudePersonal, fiveHour: 0.99, weekly: 0.99)]), [])
  }

  /// ⟲ Usage off: no limit is known, so nothing is at its limit.
  func testUsageOffKnowsNoLimit() {
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0)], isUsageOn: false), [])
  }

  /// ⟲ A stale or unknown reading, or no reading at all, is not a limit.
  func testOnlyExactFactsCount() {
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0, freshness: .stale)]), [])
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0, freshness: .unknown)]), [])
    XCTAssertEqual(atLimit([]), [])
  }

  /// ⟲ Every account must be at its limit: one with room left keeps the provider usable.
  func testEveryAccountMustBeAtItsLimit() {
    let accounts: [Subscription] = [.codexPersonal, .codexWork]
    XCTAssertEqual(
      atLimit([quota(.codexPersonal, fiveHour: 1.0), quota(.codexWork, weekly: 0.2)], accounts: accounts), [])
    XCTAssertEqual(
      atLimit([quota(.codexPersonal, fiveHour: 1.0), quota(.codexWork, weekly: 1.0)], accounts: accounts), [.codex])
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0)], accounts: accounts), [], "Work has no reading")
  }

  /// A full model bucket is not the plan's limit: the session takes the provider's default model.
  func testAFullModelBucketIsNotThePlansLimit() {
    XCTAssertEqual(atLimit([quota(.claudePersonal, perModel: ["fable": 1.0])]), [])
  }

  /// A provider with no account on this Mac has no known limit.
  func testAProviderWithNoAccountIsNotAtItsLimit() {
    XCTAssertEqual(atLimit([quota(.codexPersonal, fiveHour: 1.0)], accounts: [.claudePersonal]), [])
  }
}
