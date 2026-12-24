import Foundation
import XCTest

@testable import SessionPaneCore

/// Step 6 U2 — `alertedPanes` is the set of panes whose waiting notification is out: Corc's waiting asks.
final class WaitingAlertPolicyAlertedPanesTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()
  private let waiting = PaneStatus.waiting(sinceNanos: 1)
  private let second: UInt64 = 1_000_000_000

  /// ⟲ An alert puts the pane in; focusing it, or the pane working again, takes it out.
  func testAlertedPanesFollowTheOutstandingAlerts() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], appIsFrontmost: false, nowNanos: 0)
    XCTAssertEqual(policy.alertedPanes, [])
    _ = policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: second)
    XCTAssertEqual(policy.alertedPanes, [a, b])
    XCTAssertTrue(policy.acknowledge(a))
    XCTAssertEqual(policy.alertedPanes, [b], "Chase focused it")
    _ = policy.update(statuses: [a: waiting, b: .working], appIsFrontmost: false, nowNanos: 2 * second)
    XCTAssertEqual(policy.alertedPanes, [], "it works again")
  }

  /// A pane seen on screen when it went Waiting was never alerted, so it is no ask.
  func testAPaneChaseSawIsNeverAlerted() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: true, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: true, nowNanos: second)
    XCTAssertEqual(policy.alertedPanes, [])
  }

  /// Turning the alerts off clears every one.
  func testAlertsOffClearsEveryAlertedPane() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    policy.isEnabled = false
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second)
    XCTAssertEqual(policy.alertedPanes, [])
  }
}
