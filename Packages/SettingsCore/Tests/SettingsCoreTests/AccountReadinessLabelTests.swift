import SessionAllocation
import SettingsCore
import XCTest

/// Settings ▸ Agents ▸ Accounts on This Mac shows each account's readiness (plan §5.3).
final class AccountReadinessLabelTests: XCTestCase {
  /// ⟲ Every state's label is pinned; "unknown" says why when usage is off.
  func testEveryStateHasItsLabel() {
    let labels: [AccountReadiness: String] = [
      .ready: "signed in",
      .signedOut: "signed out",
      .noSubscriptionSignIn: "not signed in to a plan",
      .notInstalled: "not installed",
      .noAccount: "no account folder",
      .unknown: "unknown",
    ]
    for state in AccountReadiness.allCases {
      XCTAssertEqual(AccountReadinessLabel.text(state, isUsageOn: true), labels[state], "\(state)")
    }
  }

  /// ⟲ With usage off, readiness can only be unknown for a found account: the label says so.
  func testUnknownWithUsageOffSaysUsageIsOff() {
    XCTAssertEqual(AccountReadinessLabel.text(.unknown, isUsageOn: false), "unknown — usage is off")
    XCTAssertEqual(AccountReadinessLabel.text(.noAccount, isUsageOn: false), "no account folder")
  }
}
