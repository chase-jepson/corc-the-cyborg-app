import SessionAllocation
import XCTest
@testable import UsageCore

/// The toolbar's usage button shows the fullest current window across the accounts.
final class UsagePeakTests: XCTestCase {
  /// 2026-09-28T19:22:00Z, as in the row tests.
  private let now = Date(timeIntervalSince1970: 1_790_623_320)
  private let utc = TimeZone(identifier: "UTC")!

  private func reading(fiveHour: Double? = 42, weekly: Double? = 61, resetsAt: Date? = nil) -> UsageReading {
    UsageReading(
      plan: "max", fiveHour: fiveHour.map { UsageWindow(usedPercent: $0, resetsAt: resetsAt) },
      weekly: weekly.map { UsageWindow(usedPercent: $0, resetsAt: resetsAt) }, perModel: [:],
      observedAt: now.addingTimeInterval(-60), source: .live)
  }

  private func account(_ subscription: Subscription, _ state: UsageState) -> AccountUsage {
    AccountUsage(
      subscription: subscription, state: state,
      quota: QuotaFactsMapper.map(state, subscription: subscription, now: now), isRefreshing: false)
  }

  private func section(_ accounts: [AccountUsage], isEnabled: Bool = true) -> UsageSectionModel {
    UsageSectionModel(isEnabled: isEnabled, accounts: accounts, now: now, timeZone: utc)
  }

  // MARK: peak

  func testPeakIsTheFullestWindowAcrossAccounts() {
    let peak = section([
      account(.claudePersonal, .fresh(reading(fiveHour: 42, weekly: 61))),
      account(.codexPersonal, .fresh(reading(fiveHour: nil, weekly: 80))),
    ]).peak

    XCTAssertEqual(peak?.accountTitle, "Codex · Personal")
    XCTAssertEqual(peak?.cell.label, "Week")
    XCTAssertEqual(peak?.cell.percentText, "80%")
  }

  func testPeakIgnoresStaleNumbers() {
    let peak = section([
      account(.claudePersonal, .stale(reading(fiveHour: 95, weekly: 90))),
      account(.codexPersonal, .fresh(reading(fiveHour: nil, weekly: 10))),
    ]).peak

    XCTAssertEqual(peak?.accountTitle, "Codex · Personal")
    XCTAssertEqual(peak?.cell.percentText, "10%")
  }

  func testPeakOnATieIsTheFirstAccountsWindow() {
    let peak = section([
      account(.claudePersonal, .fresh(reading(fiveHour: 50, weekly: 20))),
      account(.codexPersonal, .fresh(reading(fiveHour: nil, weekly: 50))),
    ]).peak

    XCTAssertEqual(peak?.accountTitle, "Claude · Personal")
    XCTAssertEqual(peak?.cell.label, "5h")
  }

  func testNoPeakWhileOffOrWithoutCurrentNumbers() {
    XCTAssertNil(section([account(.claudePersonal, .fresh(reading()))], isEnabled: false).peak)
    XCTAssertNil(section([]).peak)
    XCTAssertNil(section([account(.claudePersonal, .unsupported), account(.codexPersonal, .stale(reading()))]).peak)
  }
}
