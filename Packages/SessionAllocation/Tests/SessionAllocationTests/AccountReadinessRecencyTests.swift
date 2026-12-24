import XCTest
@testable import SessionAllocation

/// review-pp5 LOW-1 — when usage and the sign-in check disagree and both say when, the newer answer
/// counts; without dates the order of the cases still decides. Never a "signed out" the dateless order
/// would not give.
final class AccountReadinessRecencyTests: XCTestCase {
  private let earlier = Date(timeIntervalSince1970: 1_790_000_000)
  private let later = Date(timeIntervalSince1970: 1_790_000_060)

  private func readiness(
    usage: SignInSignal, usageAt: Date?, check: SignInSignal, checkAt: Date?
  ) -> AccountReadiness {
    AccountReadiness(
      AccountReadinessFacts(
        isInstalled: true, hasAccountFolder: true, usage: usage, usageAt: usageAt, signInCheck: check,
        signInCheckAt: checkAt))
  }

  /// ⟲ A sign-in from a terminal: the check said "signed out", then a usage reading arrived. The newer
  /// reading counts — the Settings row reads "signed in" and New Session stops asking.
  func testNewerUsageReadingBeatsAnOlderSignedOutCheck() {
    let state = readiness(usage: .signedIn, usageAt: later, check: .signedOut, checkAt: earlier)
    XCTAssertEqual(state, .ready)
    let start = LaunchProviderChoice.start(
      provider: .claude, readiness: LaunchReadiness(providers: ProviderReadiness(accounts: [.claudePersonal: state])))
    XCTAssertEqual(start, .quiet)
  }

  /// ⟲ A "signed in to a plan" check newer than usage's old "not signed in" counts.
  func testNewerSignedInCheckBeatsAnOlderNotSignedInReading() {
    XCTAssertEqual(readiness(usage: .noSubscriptionSignIn, usageAt: earlier, check: .signedIn, checkAt: later), .ready)
  }

  /// ⟲ A sign-out after the last reading is believed: the newer "signed out" check counts.
  func testNewerSignedOutCheckBeatsAnOlderReading() {
    XCTAssertEqual(readiness(usage: .signedIn, usageAt: earlier, check: .signedOut, checkAt: later), .signedOut)
  }

  /// ⟲ A newer "not signed in" reading beats an older "signed in" check.
  func testNewerNotSignedInReadingBeatsAnOlderSignedInCheck() {
    XCTAssertEqual(
      readiness(usage: .noSubscriptionSignIn, usageAt: later, check: .signedIn, checkAt: earlier),
      .noSubscriptionSignIn)
  }

  /// ⟲ No date on either side, or the same date: the order of the cases decides, as before.
  func testWithoutTwoDifferentDatesTheCaseOrderDecides() {
    XCTAssertEqual(readiness(usage: .signedIn, usageAt: later, check: .signedOut, checkAt: nil), .signedOut)
    XCTAssertEqual(readiness(usage: .signedIn, usageAt: nil, check: .signedOut, checkAt: later), .signedOut)
    XCTAssertEqual(readiness(usage: .signedIn, usageAt: later, check: .signedOut, checkAt: later), .signedOut)
    XCTAssertEqual(
      readiness(usage: .noSubscriptionSignIn, usageAt: nil, check: .signedIn, checkAt: nil), .noSubscriptionSignIn)
  }

  /// ⟲ An unknown side never wins by being newer: the known side counts.
  func testUnknownNeverWinsByBeingNewer() {
    XCTAssertEqual(readiness(usage: .unknown, usageAt: later, check: .signedOut, checkAt: earlier), .signedOut)
    XCTAssertEqual(readiness(usage: .signedIn, usageAt: earlier, check: .unknown, checkAt: later), .ready)
  }

  /// ⟲ Never a false "signed out": over every pair of signals and every order of dates, the dated
  /// answer is "signed out" only when the dateless order also says "signed out".
  func testDatesNeverAddASignedOut() {
    let dates: [Date?] = [nil, earlier, later]
    for usage in SignInSignal.allCases {
      for check in SignInSignal.allCases {
        let dateless = readiness(usage: usage, usageAt: nil, check: check, checkAt: nil)
        for usageAt in dates {
          for checkAt in dates {
            let dated = readiness(usage: usage, usageAt: usageAt, check: check, checkAt: checkAt)
            if dated == .signedOut {
              XCTAssertEqual(dateless, .signedOut, "usage \(usage)@\(String(describing: usageAt)), check \(check)")
            }
          }
        }
      }
    }
  }
}
