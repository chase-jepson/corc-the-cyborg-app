import SessionAllocation
import XCTest
@testable import UsageCore

/// S3.1/S3.2 — the Usage section as a whole: "Show usage" while off, one row per account while on,
/// and the Refresh button's busy state.
final class UsageSectionModelTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_623_320)

  private func account(_ subscription: Subscription, _ state: UsageState, refreshing: Bool = false) -> AccountUsage {
    AccountUsage(
      subscription: subscription, state: state,
      quota: QuotaFactsMapper.map(state, subscription: subscription, now: now), isRefreshing: refreshing)
  }

  private func rowIDs(_ model: UsageSectionModel) -> [String] {
    guard case .rows(let rows) = model.content else { return [] }
    return rows.map(\.id)
  }

  /// ⟲ Off shows the single "Show usage" button — whatever the accounts still report.
  func testOffShowsOnlyTheShowUsageButton() {
    let model = UsageSectionModel(
      isEnabled: false, accounts: [account(.claudePersonal, .unsupported)], now: now)
    XCTAssertEqual(model.content, .off)
    XCTAssertFalse(model.isRefreshing)
  }

  /// ⟲ One row per account the store reports, in its order — never a fixed two.
  func testOneRowPerAccountInStoreOrder() {
    let accounts = [
      account(.codexWork, .unsupported), account(.claudePersonal, .unsupported),
      account(.codexPersonal, .unavailable(reason: "no answer")),
    ]
    let model = UsageSectionModel(isEnabled: true, accounts: accounts, now: now)
    XCTAssertEqual(rowIDs(model), ["codex-work", "claude-personal", "codex-personal"])
  }

  /// ⟲ The Refresh button is busy while any account's probe runs.
  func testBusyWhileAnyProbeRuns() {
    let idle = [account(.claudePersonal, .unsupported), account(.codexPersonal, .unsupported)]
    XCTAssertFalse(UsageSectionModel(isEnabled: true, accounts: idle, now: now).isRefreshing)
    let busy = [account(.claudePersonal, .unsupported), account(.codexPersonal, .unsupported, refreshing: true)]
    XCTAssertTrue(UsageSectionModel(isEnabled: true, accounts: busy, now: now).isRefreshing)
  }

  /// On with no accounts on this Mac: say so rather than show an empty section.
  func testNoAccountsSaysSo() {
    XCTAssertEqual(UsageSectionModel(isEnabled: true, accounts: [], now: now).content, .noAccounts)
  }
}
