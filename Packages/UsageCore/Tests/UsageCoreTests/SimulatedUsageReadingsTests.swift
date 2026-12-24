import SessionAllocation
import XCTest
@testable import UsageCore

/// Debug ▸ Simulate Usage Reading: the override applies on read, window by window, account by account.
final class SimulatedUsageReadingsTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)
  private let reset = Date(timeIntervalSince1970: 1_790_100_000)
  private let claude = Subscription.claudePersonal
  private let codex = Subscription(provider: .codex, workspace: .personal)

  private func real(_ subscription: Subscription, fiveHour: Double, weekly: Double) -> MappedQuota {
    let state = UsageState.fresh(
      UsageReading(
        plan: "max", fiveHour: UsageWindow(usedPercent: fiveHour, resetsAt: reset),
        weekly: UsageWindow(usedPercent: weekly, resetsAt: reset.addingTimeInterval(60)),
        perModel: ["opus": UsageWindow(usedPercent: 50)], observedAt: now.addingTimeInterval(-30), source: .live))
    return QuotaFactsMapper.map(state, subscription: subscription, now: now)
  }

  func testAnOverrideReplacesOnlyItsWindowOfItsAccount() {
    let quotas = [claude: real(claude, fiveHour: 10, weekly: 20), codex: real(codex, fiveHour: 30, weekly: 40)]
    let sim = SimulatedUsageReadings().setting(.fiveHour, of: claude, toPercent: 92)
    let out = sim.applied(to: quotas, accounts: [claude, codex], now: now)
    XCTAssertEqual(out[claude]?.facts.fiveHourFraction ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(out[claude]?.facts.resets.fiveHourReset, now.addingTimeInterval(3600))
    XCTAssertEqual(out[claude]?.facts.weeklyFraction ?? 0, 0.20, accuracy: 1e-9)
    XCTAssertEqual(out[claude]?.facts.resets.weeklyReset, reset.addingTimeInterval(60))
    XCTAssertEqual(out[claude]?.facts.perModelFraction["opus"] ?? 0, 0.5, accuracy: 1e-9)
    XCTAssertEqual(out[codex], quotas[codex])
  }

  func testAWeeklyOverrideResetsInThreeDaysAndKeepsTheFiveHour() {
    let quotas = [codex: real(codex, fiveHour: 30, weekly: 40)]
    let sim = SimulatedUsageReadings().setting(.weekly, of: codex, toPercent: 92)
    let out = sim.applied(to: quotas, accounts: [codex], now: now)[codex]
    XCTAssertEqual(out?.facts.weeklyFraction ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(out?.facts.resets.weeklyReset, now.addingTimeInterval(3 * 24 * 3600))
    XCTAssertEqual(out?.facts.fiveHourFraction ?? 0, 0.30, accuracy: 1e-9)
    XCTAssertEqual(out?.facts.freshness, .exact)
  }

  func testAnAccountWithNoRealReadingGetsOnlyThatWindow() {
    let sim = SimulatedUsageReadings().setting(.fiveHour, of: claude, toPercent: 92)
    let out = sim.applied(to: [:], accounts: [claude], now: now)[claude]
    XCTAssertEqual(out?.facts.fiveHourFraction ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(out?.hasFiveHourWindow, true)
    XCTAssertEqual(out?.hasWeeklyWindow, false)
  }

  func testClearingRestoresTheRealReading() {
    let quotas = [claude: real(claude, fiveHour: 10, weekly: 20)]
    let sim = SimulatedUsageReadings().setting(.fiveHour, of: claude, toPercent: 92)
    XCTAssertNotEqual(sim.applied(to: quotas, accounts: [claude], now: now), quotas)
    XCTAssertEqual(SimulatedUsageReadings().applied(to: quotas, accounts: [claude], now: now), quotas)
  }

  func testALaterRealRefreshKeepsTheOverride() {
    let sim = SimulatedUsageReadings().setting(.weekly, of: claude, toPercent: 92)
    let first = sim.applied(to: [claude: real(claude, fiveHour: 10, weekly: 20)], accounts: [claude], now: now)
    let second = sim.applied(to: [claude: real(claude, fiveHour: 15, weekly: 25)], accounts: [claude], now: now)
    XCTAssertEqual(first[claude]?.facts.weeklyFraction ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(second[claude]?.facts.weeklyFraction ?? 0, 0.92, accuracy: 1e-9)
    XCTAssertEqual(second[claude]?.facts.fiveHourFraction ?? 0, 0.15, accuracy: 1e-9)
  }
}
