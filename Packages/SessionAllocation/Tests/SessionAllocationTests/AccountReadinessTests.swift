import XCTest
@testable import SessionAllocation

/// Provider parity PP1 (plan §5.2, A6, A8) — one account's readiness: the first §5.2 row that applies,
/// from plain facts. Each row, and each place where two rows meet, is pinned.
final class AccountReadinessTests: XCTestCase {
  private func readiness(
    installed: Bool = true, folder: Bool = true, usage: SignInSignal = .unknown, check: SignInSignal = .unknown
  ) -> AccountReadiness {
    AccountReadiness(
      AccountReadinessFacts(isInstalled: installed, hasAccountFolder: folder, usage: usage, signInCheck: check))
  }

  // MARK: One row each

  /// ⟲ No binary at app launch.
  func testNoBinaryIsNotInstalled() {
    XCTAssertEqual(readiness(installed: false), .notInstalled)
  }

  /// ⟲ No config folder.
  func testNoFolderIsNoAccount() {
    XCTAssertEqual(readiness(folder: false), .noAccount)
  }

  /// ⟲ Only the sign-in check (PP5) can say "signed out".
  func testSignInCheckSignedOutIsSignedOut() {
    XCTAssertEqual(readiness(check: .signedOut), .signedOut)
  }

  /// ⟲ Usage's "not signed in" is its own row: it also covers an API-key-only login, so it is never
  /// "signed out" (A6).
  func testUsageNotSignedInIsNoSubscriptionSignInNeverSignedOut() {
    XCTAssertEqual(readiness(usage: .noSubscriptionSignIn), .noSubscriptionSignIn)
  }

  /// ⟲ A usage reading, or a signed-in check, is ready.
  func testUsageReadingIsReady() {
    XCTAssertEqual(readiness(usage: .signedIn), .ready)
  }

  /// ⟲ The sign-in check alone can say ready (PP5, with usage off).
  func testSignInCheckSignedInIsReady() {
    XCTAssertEqual(readiness(check: .signedIn), .ready)
  }

  /// ⟲ Usage off, no reading, no sign-in check: unknown — never ready.
  func testNoSignalIsUnknown() {
    XCTAssertEqual(readiness(), .unknown)
  }

  // MARK: The first row that applies wins

  /// ⟲ A missing binary is named first, even with no folder and a reading from before.
  func testNotInstalledWinsOverEveryOtherFact() {
    XCTAssertEqual(readiness(installed: false, folder: false, usage: .signedIn, check: .signedIn), .notInstalled)
    XCTAssertEqual(readiness(installed: false, usage: .noSubscriptionSignIn, check: .signedOut), .notInstalled)
  }

  /// ⟲ A missing folder beats any sign-in signal.
  func testNoAccountWinsOverSignInSignals() {
    XCTAssertEqual(readiness(folder: false, usage: .signedIn, check: .signedIn), .noAccount)
    XCTAssertEqual(readiness(folder: false, usage: .noSubscriptionSignIn, check: .signedOut), .noAccount)
  }

  /// ⟲ A signed-out check beats a reading from before the sign-out.
  func testSignedOutCheckWinsOverAnOlderReading() {
    XCTAssertEqual(readiness(usage: .signedIn, check: .signedOut), .signedOut)
    XCTAssertEqual(readiness(usage: .noSubscriptionSignIn, check: .signedOut), .signedOut)
  }

  /// ⟲ The CLI is signed in (the check), but not to a plan (usage) — an API-key login: not ready.
  func testNoPlanFromUsageWinsOverASignedInCheck() {
    XCTAssertEqual(readiness(usage: .noSubscriptionSignIn, check: .signedIn), .noSubscriptionSignIn)
  }

  // MARK: Text

  /// ⟲ The §5.2 "Shown as" texts, for each provider. Ready and unknown have none — and so never move a
  /// pick (`LaunchProviderChoice`).
  func testReasonTextsArePinned() {
    let claude: [AccountReadiness: String?] = [
      .notInstalled: "Claude isn't installed",
      .noAccount: "No Claude account",
      .signedOut: "Claude is signed out",
      .noSubscriptionSignIn: "Claude isn't signed in to a plan",
      .ready: nil,
      .unknown: nil,
    ]
    for state in AccountReadiness.allCases {
      XCTAssertEqual(state.reason(for: .claude), claude[state] ?? nil, "\(state)")
    }
    XCTAssertEqual(AccountReadiness.notInstalled.reason(for: .codex), "Codex isn't installed")
    XCTAssertEqual(AccountReadiness.noAccount.reason(for: .codex), "No Codex account")
    XCTAssertEqual(AccountReadiness.signedOut.reason(for: .codex), "Codex is signed out")
    XCTAssertEqual(AccountReadiness.noSubscriptionSignIn.reason(for: .codex), "Codex isn't signed in to a plan")
  }
}
