import Foundation
import SessionAllocation
import XCTest
@testable import UsageCore

/// Provider parity PP1 #2 (plan §5.2, A6) — usage's word on an account's sign-in. Only a typed
/// `notSignedIn` says anything negative, and it never says "signed out".
final class ReadinessSignalMapperTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_040)

  private func account(_ state: UsageState, failure: UsageFailure? = nil) -> AccountUsage {
    AccountUsage(
      subscription: .claudePersonal, state: state,
      quota: QuotaFactsMapper.map(state, subscription: .claudePersonal, now: now), failure: failure,
      isRefreshing: false)
  }

  private func reading(_ source: UsageSource) -> UsageReading {
    UsageReading(
      plan: "max", fiveHour: UsageWindow(usedPercent: 10), weekly: UsageWindow(usedPercent: 20), observedAt: now,
      source: source)
  }

  private func signal(_ state: UsageState, failure: UsageFailure? = nil) -> SignInSignal {
    ReadinessSignalMapper.signal(for: account(state, failure: failure))
  }

  private let otherFailures: [UsageFailure] = [
    .usageUnreadable, .authRejected, .rateLimited, .timedOut, .configDirMissing, .launchFailed, .malformed,
    .providerError,
  ]

  /// ⟲ A6: usage's "not signed in" is `noSubscriptionSignIn` — never `signedOut`, since an
  /// API-key-only login looks the same.
  func testNotSignedInIsNoSubscriptionSignInNeverSignedOut() {
    let mapped = signal(.unavailable(reason: UsageFailure.notSignedIn.shortReason), failure: .notSignedIn)
    XCTAssertEqual(mapped, .noSubscriptionSignIn)
    XCTAssertNotEqual(mapped, .signedOut)
  }

  /// ⟲ Every other failure is unknown — none of them says the account is not ready.
  func testEveryOtherFailureIsUnknown() {
    for failure in otherFailures {
      XCTAssertEqual(signal(.unavailable(reason: failure.shortReason), failure: failure), .unknown, "\(failure)")
    }
  }

  /// ⟲ `unsupported` (no plan limits) is unknown until PP0 shows what it means.
  func testUnsupportedIsUnknown() {
    XCTAssertEqual(signal(.unsupported), .unknown)
  }

  /// ⟲ Usage off is unknown, even if a failure from before the switch were passed along.
  func testOffIsUnknownEvenWithAFailure() {
    XCTAssertEqual(signal(.off), .unknown)
    XCTAssertEqual(signal(.off, failure: .notSignedIn), .unknown)
  }

  /// ⟲ No reading yet, a reading over an hour old, or no account at all: unknown.
  func testNoReadingIsUnknown() {
    XCTAssertEqual(signal(.unavailable(reason: FreshnessClassifier.noReadingReason)), .unknown)
    XCTAssertEqual(signal(.unavailable(reason: FreshnessClassifier.tooOldReason)), .unknown)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: nil), .unknown)
  }

  /// ⟲ A fresh or stale reading is signed in — live, or a Codex rollout event.
  func testFreshOrStaleReadingIsSignedIn() {
    XCTAssertEqual(signal(.fresh(reading(.live))), .signedIn)
    XCTAssertEqual(signal(.stale(reading(.live))), .signedIn)
    XCTAssertEqual(signal(.stale(reading(.rollout))), .signedIn)
  }

  /// ⟲ Claude's replayed snapshot comes from a failed fetch (a 429 or a rejected sign-in), so it
  /// proves nothing about the sign-in now.
  func testReplayedSnapshotIsUnknown() {
    XCTAssertEqual(signal(.stale(reading(.fallbackSnapshot))), .unknown)
  }
}
