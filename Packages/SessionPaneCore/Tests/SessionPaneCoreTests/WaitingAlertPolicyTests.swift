import Foundation
import XCTest

@testable import SessionPaneCore

final class WaitingAlertPolicyTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()
  private let waiting = PaneStatus.waiting(sinceNanos: 1)
  private let second: UInt64 = 1_000_000_000

  func testWorkingThenWaitingInBackgroundAlertsOnce() {
    var policy = WaitingAlertPolicy()
    XCTAssertEqual(policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0).alerts, [])
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [a])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second).alerts, [], "no repeat while waiting")
  }

  func testWorkingThenIdleNeverAlerts() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    let update = policy.update(statuses: [a: .idle(sinceNanos: 1)], appIsFrontmost: false, nowNanos: second)
    XCTAssertEqual(update.alerts, [], "an idle shell is not waiting on you")
  }

  func testTransitionWhileFrontmostNeverAlertsLater() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: true, nowNanos: 0).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: true, nowNanos: second).alerts, [])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second).alerts, [],
      "the transition was already seen")
  }

  func testWorkingAgainAfterTheCooldownRearmsTheAlert() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [a])
    let later = second + WaitingAlertPolicy.notificationCooldownNanos
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: later).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: later + second).alerts, [a])
  }

  // M1: a pane flickering Working → Waiting (e.g. redraws) must not notify again and again.
  func testASecondTransitionInsideTheCooldownDoesNotAlert() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [a])
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 10 * second).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 20 * second).alerts, [])
  }

  func testTheCooldownIsPerPane() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], appIsFrontmost: false, nowNanos: 0).alerts
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: .working], appIsFrontmost: false, nowNanos: second).alerts, [a])
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: 2 * second).alerts, [b])
  }

  func testCooldownIsOneMinute() {
    XCTAssertEqual(WaitingAlertPolicy.notificationCooldownNanos, 60_000_000_000)
  }

  func testFirstSeenAlreadyWaitingDoesNotAlert() {
    var policy = WaitingAlertPolicy()
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 0).alerts, [])
  }

  func testExitNeverAlerts() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0).alerts
    XCTAssertEqual(policy.update(statuses: [a: .exited(.code(0))], appIsFrontmost: false, nowNanos: second).alerts, [])
  }

  func testForgottenPaneStartsFreshIfSeenAgain() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0).alerts
    _ = policy.update(statuses: [:], appIsFrontmost: false, nowNanos: second).alerts
    XCTAssertEqual(
      policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second).alerts, [], "no remembered working phase")
  }

  // L5: a delivered notification goes away once it no longer applies.

  func testANotifiedPaneThatWorksAgainIsCleared() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second).cleared, [])
    XCTAssertEqual(policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 3 * second).cleared, [a])
    XCTAssertEqual(
      policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 4 * second).cleared, [], "cleared once")
  }

  func testANotifiedPaneThatExitsOrClosesIsCleared() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: second)
    XCTAssertEqual(
      policy.update(statuses: [a: .exited(.code(0))], appIsFrontmost: false, nowNanos: 2 * second).cleared.sorted {
        $0.uuidString < $1.uuidString
      },
      [a, b].sorted { $0.uuidString < $1.uuidString })
  }

  func testFocusingANotifiedPaneClearsItOnce() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    XCTAssertTrue(policy.acknowledge(a))
    XCTAssertFalse(policy.acknowledge(a))
    XCTAssertEqual(policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 2 * second).cleared, [])
  }

  func testFocusingAPaneWithNoNotificationClearsNothing() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    XCTAssertFalse(policy.acknowledge(a))
  }

  // M-A: a transition inside the cooldown is not dropped — it alerts once the cooldown ends if the
  // pane is still waiting and CommandOS is still in the background.
  func testATransitionInsideTheCooldownAlertsWhenTheCooldownEnds() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [a])
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 10 * second)
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 30 * second).alerts, [])
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 60 * second).alerts, [])
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: due).alerts, [a])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 300 * second).alerts, [], "only once")
  }

  func testAPendingAlertIsDroppedIfThePaneWorksAgain() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 10 * second)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 30 * second)
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 40 * second)
    XCTAssertEqual(policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 300 * second).alerts, [])
  }

  func testAPendingAlertDueWhileFrontmostIsSeenNotPostedLater() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 10 * second)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 30 * second)
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: true, nowNanos: 100 * second).alerts, [])
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 101 * second).alerts, [])
  }

  // LOW-2: a held-back alert must not post for a pane Chase already looked at.
  private func policyWithAPendingAlert() -> WaitingAlertPolicy {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 10 * second)
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 30 * second)
    return policy
  }

  func testComingToTheFrontBeforeTheCooldownEndsDropsAPendingAlert() {
    var policy = policyWithAPendingAlert()
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: true, nowNanos: 40 * second)
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: due).alerts, [])
  }

  func testFocusingThePaneDropsAPendingAlert() {
    var policy = policyWithAPendingAlert()
    _ = policy.acknowledge(a)
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: due).alerts, [])
  }

  // A8: Settings ▸ "Notify when an agent is waiting" off.

  func testWhileOffATransitionDoesNotAlert() {
    var policy = WaitingAlertPolicy()
    policy.isEnabled = false
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [])
  }

  func testReenablingDoesNotAlertForAPaneThatWentWaitingWhileOff() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    policy.isEnabled = false
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second)
    policy.isEnabled = true
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 2 * second).alerts, [])
  }

  /// Phases are tracked while off, so a pane seen working then keeps its transition after re-enabling.
  func testAPaneSeenWorkingWhileOffAlertsWhenItGoesWaitingAfterReenabling() {
    var policy = WaitingAlertPolicy()
    policy.isEnabled = false
    _ = policy.update(statuses: [a: .working], appIsFrontmost: false, nowNanos: 0)
    policy.isEnabled = true
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: second).alerts, [a])
  }

  func testAHeldBackTransitionDoesNotAlertAfterReenabling() {
    var policy = policyWithAPendingAlert()
    policy.isEnabled = false
    _ = policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: 40 * second)
    policy.isEnabled = true
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting], appIsFrontmost: false, nowNanos: due).alerts, [])
  }

  // F4: turning alerts off also removes waiting notifications delivered before a relaunch — found by
  // identifier, so usage alerts and agent notices must never match.
  func testAWaitingAlertIsKnownByItsIdentifier() {
    XCTAssertTrue(WaitingAlertPolicy.isWaitingAlert(identifier: WaitingAlertPolicy.notificationIdentifier(for: a)))
  }

  func testOtherNotificationsAreNotWaitingAlerts() {
    for identifier in [
      "usage-claude-personal-5h-75", "codex-different-conversation-\(a.uuidString)", "waiting-", "waiting-soon",
      "waiting\(a.uuidString)", "",
    ] {
      XCTAssertFalse(WaitingAlertPolicy.isWaitingAlert(identifier: identifier), identifier)
    }
  }

  func testTurningOffClearsEveryDeliveredNotificationOnce() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], appIsFrontmost: false, nowNanos: 0)
    _ = policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: second)
    policy.isEnabled = false
    XCTAssertEqual(
      Set(policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: 2 * second).cleared), [a, b])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: false, nowNanos: 3 * second).cleared, [],
      "cleared once")
  }

  // MARK: Quiet turn ends (PF11, review-i1a MED-7)

  private func update(
    _ policy: inout WaitingAlertPolicy, _ status: PaneStatus, quiet: Bool, at nanos: UInt64
  ) -> WaitingAlertUpdate {
    policy.update(statuses: [a: status], visiblePanes: [], quietTurnEnds: quiet ? [a] : [], nowNanos: nanos)
  }

  /// ⟲ A rotation turn's end raises no alert, and is reported so the caller forgets its origin; the next
  /// turn end (the origin forgotten) alerts as always.
  func testOnlyARotationTurnsEndIsSkipped() {
    var policy = WaitingAlertPolicy()
    _ = update(&policy, .working, quiet: true, at: 0)
    let end = update(&policy, waiting, quiet: true, at: second)
    XCTAssertEqual(end.alerts, [])
    XCTAssertEqual(end.quietedTurnEnds, [a])
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: 2 * second).quietedTurnEnds, [], "reported once")
    _ = update(&policy, .working, quiet: false, at: 3 * second)
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: 4 * second).alerts, [a])
  }

  /// ⟲ A wait the caller no longer counts as quiet — a permission prompt or an elicitation during the
  /// rotation turn — alerts; and a quiet pane is never "seen", so a transition held back for it stays.
  func testAWaitThatIsNotQuietAlertsDuringARotation() {
    var policy = WaitingAlertPolicy()
    _ = update(&policy, .working, quiet: true, at: 0)
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: second).alerts, [a], "the permission prompt alerts")
  }

  /// ⟲ An alert held back by the cooldown before the rotation turn started is not cleared by it: it comes
  /// back when the turn ends.
  func testAnAlertHeldBackBeforeARotationTurnComesBackWhenItEnds() {
    var policy = WaitingAlertPolicy()
    _ = update(&policy, .working, quiet: false, at: 0)
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: second).alerts, [a])
    _ = update(&policy, .working, quiet: false, at: 10 * second)
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: 20 * second).alerts, [], "held back by the cooldown")
    _ = update(&policy, .working, quiet: true, at: 30 * second)
    let end = update(&policy, waiting, quiet: true, at: 70 * second)
    XCTAssertEqual(end.alerts, [a], "the alert held back before the rotation turn")
    XCTAssertEqual(end.quietedTurnEnds, [a])
  }

  /// ⟲ A notification delivered before the rotation turn stays while the turn works and after it ends;
  /// Chase's own next turn clears it as always.
  func testANotificationDeliveredBeforeARotationTurnIsNotClearedByIt() {
    var policy = WaitingAlertPolicy()
    _ = update(&policy, .working, quiet: false, at: 0)
    XCTAssertEqual(update(&policy, waiting, quiet: false, at: second).alerts, [a])
    XCTAssertEqual(update(&policy, .working, quiet: true, at: 2 * second).cleared, [], "the rotation turn works")
    let end = update(&policy, waiting, quiet: true, at: 3 * second)
    XCTAssertEqual(end.cleared, [])
    XCTAssertEqual(end.alerts, [], "no second notification")
    XCTAssertEqual(update(&policy, .working, quiet: false, at: 4 * second).cleared, [a], "his own turn clears it")
  }
}
