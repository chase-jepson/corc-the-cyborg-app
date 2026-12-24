import XCTest
@testable import SessionAllocation

/// Provider parity PP1 (plan §5.2) — a provider is as ready as its best account, in a pinned order:
/// ready > unknown > noSubscriptionSignIn > signedOut > noAccount > notInstalled.
final class ProviderReadinessTests: XCTestCase {
  private let pinnedOrder: [AccountReadiness] = [
    .ready, .unknown, .noSubscriptionSignIn, .signedOut, .noAccount, .notInstalled,
  ]

  /// ⟲ Every pair, in both account orders: the better state wins.
  func testBestAccountFollowsThePinnedOrder() {
    for (betterIndex, better) in pinnedOrder.enumerated() {
      for worse in pinnedOrder[(betterIndex + 1)...] {
        for (personal, work) in [(better, worse), (worse, better)] {
          let readiness = ProviderReadiness(accounts: [.claudePersonal: personal, .claudeWork: work])
          XCTAssertEqual(readiness[.claude], better, "personal \(personal), work \(work)")
        }
      }
    }
  }

  /// The pinned list covers every state, so a new state cannot slip in unordered.
  func testPinnedOrderCoversEveryState() {
    XCTAssertEqual(Set(pinnedOrder), Set(AccountReadiness.allCases))
    XCTAssertEqual(pinnedOrder.count, AccountReadiness.allCases.count)
  }

  /// ⟲ One provider's accounts never decide the other's.
  func testEachProviderReadsOnlyItsOwnAccounts() {
    let readiness = ProviderReadiness(accounts: [
      .claudePersonal: .signedOut, .claudeWork: .noAccount, .codexPersonal: .ready,
    ])
    XCTAssertEqual(readiness[.claude], .signedOut)
    XCTAssertEqual(readiness[.codex], .ready)
  }

  /// ⟲ A provider with no account facts is unknown — no facts, no claim, and so no move.
  func testProviderWithNoAccountFactsIsUnknown() {
    let readiness = ProviderReadiness(accounts: [.claudePersonal: .ready])
    XCTAssertEqual(readiness[.codex], .unknown)
    XCTAssertEqual(ProviderReadiness(accounts: [:])[.claude], .unknown)
  }
}
