import Foundation
import XCTest

@testable import SessionPaneCore

/// 2026-09-30 refinement (orchestrator call, "one banner, never zero"): a pane is seen only while
/// CommandOS is frontmost AND the pane is in the project the window shows. An agent in another project
/// alerts even while CommandOS is in front — Claude's own banner used to cover that case.
final class WaitingAlertVisibilityTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()
  private let waiting = PaneStatus.waiting(sinceNanos: 1)
  private let second: UInt64 = 1_000_000_000

  // MARK: Policy

  func testFrontmostStillAlertsForAPaneInAnotherProject() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], visiblePanes: [b], nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: .working], visiblePanes: [b], nowNanos: second).alerts, [a])
  }

  func testFrontmostDoesNotAlertForAPaneInTheShownProject() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], visiblePanes: [a], nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: .working], visiblePanes: [a], nowNanos: second).alerts, [])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting, b: .working], visiblePanes: [], nowNanos: 2 * second).alerts, [],
      "the transition was already seen")
  }

  /// A transition held back by the cooldown is news only until Chase sees the pane: switching to its
  /// project while CommandOS is in front counts as seen.
  func testSwitchingToThePanesProjectClearsItsHeldBackAlert() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working], visiblePanes: [], nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting], visiblePanes: [], nowNanos: second).alerts, [a])
    _ = policy.update(statuses: [a: .working], visiblePanes: [], nowNanos: 10 * second)
    XCTAssertEqual(
      policy.update(statuses: [a: waiting], visiblePanes: [], nowNanos: 20 * second).alerts, [], "cooling down")
    XCTAssertEqual(policy.update(statuses: [a: waiting], visiblePanes: [a], nowNanos: 30 * second).alerts, [])
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting], visiblePanes: [], nowNanos: due).alerts, [], "already seen")
  }

  /// Coming to the front with ANOTHER project shown leaves the held-back alert due.
  func testComingToTheFrontOnAnotherProjectKeepsTheHeldBackAlert() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], visiblePanes: [], nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: .working], visiblePanes: [], nowNanos: second).alerts, [a])
    _ = policy.update(statuses: [a: .working, b: .working], visiblePanes: [], nowNanos: 10 * second)
    XCTAssertEqual(
      policy.update(statuses: [a: waiting, b: .working], visiblePanes: [], nowNanos: 20 * second).alerts, [])
    XCTAssertEqual(
      policy.update(statuses: [a: waiting, b: .working], visiblePanes: [b], nowNanos: 30 * second).alerts, [])
    let due = second + WaitingAlertPolicy.notificationCooldownNanos
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: .working], visiblePanes: [b], nowNanos: due).alerts, [a])
  }

  /// The old signature is shorthand: frontmost means every watched pane is seen.
  func testFrontmostShorthandSeesEveryPane() {
    var policy = WaitingAlertPolicy()
    _ = policy.update(statuses: [a: .working, b: .working], appIsFrontmost: true, nowNanos: 0)
    XCTAssertEqual(policy.update(statuses: [a: waiting, b: waiting], appIsFrontmost: true, nowNanos: second).alerts, [])
  }

  // MARK: Which panes are seen

  private let shown = "/private/tmp/shown"
  private let other = "/private/tmp/other"

  private func seen(
    _ projects: [UUID: String], drawn: DrawnPanes?, shownProjectID: String?, appIsFrontmost: Bool = true
  ) -> Set<UUID> {
    WaitingAlertPolicy.visiblePanes(
      projectIDs: projects, shownProjectID: shownProjectID, drawn: drawn, appIsFrontmost: appIsFrontmost)
  }

  /// Seen means DRAWN (review 2026-09-30): every pane the shown project's grid draws, while CommandOS
  /// is frontmost.
  func testTheShownProjectsDrawnPanesAreSeenWhileFrontmost() {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    let drawn = DrawnPanes(layout: layout, isScrolling: false)
    XCTAssertEqual(seen([a: shown, b: shown], drawn: drawn, shownProjectID: shown), [a, b])
    XCTAssertEqual(seen([a: shown, b: shown], drawn: drawn, shownProjectID: shown, appIsFrontmost: false), [])
  }

  /// Single mode draws only the focused pane; an agent behind it is not seen.
  func testSingleModeSeesOnlyTheFocusedPane() {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    layout.mode = .single
    XCTAssertEqual(
      seen([a: shown, b: shown], drawn: DrawnPanes(layout: layout, isScrolling: false), shownProjectID: shown), [b])
  }

  /// A maximized pane hides the others.
  func testAMaximizedPaneHidesTheOthers() {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    layout.focus(a)
    layout.toggleMaximize()
    XCTAssertEqual(
      seen([a: shown, b: shown], drawn: DrawnPanes(layout: layout, isScrolling: false), shownProjectID: shown), [a])
  }

  /// Only the shown project's panes count: another project's are never seen, so a grid left over from
  /// another project sees nothing. No grid, or no shown project, sees nothing either.
  func testDrawnPanesMustBeTheShownProjects() {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    let drawn = DrawnPanes(layout: layout, isScrolling: false)
    XCTAssertEqual(seen([a: shown, b: other], drawn: drawn, shownProjectID: shown), [a])
    XCTAssertEqual(seen([a: other, b: other], drawn: drawn, shownProjectID: shown), [])
    XCTAssertEqual(seen([a: shown], drawn: nil, shownProjectID: shown), [])
    XCTAssertEqual(seen([a: shown], drawn: DrawnPanes(layout: layout, isScrolling: false), shownProjectID: nil), [])
  }

  /// Scroll mode (the Sessions area below every cell's minimum): no cell is surely on screen — Chase can
  /// scroll even the focused one away — so none counts as drawn (review 2026-09-30, never zero). The
  /// cost is a banner for a focused cell that was in view.
  func testScrollModeDrawsNothing() {
    var layout = SessionGridLayout()
    layout.append(a)
    layout.append(b)
    layout.focus(a)
    layout.focus(b)
    XCTAssertEqual(DrawnPanes(layout: layout, isScrolling: true).ids, [])
    XCTAssertEqual(DrawnPanes(layout: layout, isScrolling: false).ids, [a, b])
  }

  // MARK: Is the grid's report still good?

  private func report(at seconds: UInt64) -> GridReport {
    var layout = SessionGridLayout()
    layout.append(a)
    return GridReport(drawn: DrawnPanes(layout: layout, isScrolling: false), atNanos: seconds * second)
  }

  /// The grid refreshes every second; a report up to 2 s old still counts while its window is on screen.
  func testAFreshReportCountsWhileItsWindowIsOnScreen() {
    XCTAssertEqual(report(at: 10).drawn(nowNanos: 11 * second, isWindowOnScreen: true)?.ids, [a])
    XCTAssertEqual(
      report(at: 10).drawn(nowNanos: 10 * second + GridReport.freshnessNanos, isWindowOnScreen: true)?.ids, [a])
  }

  /// A grid that stopped refreshing (its window closed, its view gone) vouches for nothing.
  func testAStaleReportCountsForNothing() {
    XCTAssertNil(report(at: 10).drawn(nowNanos: 10 * second + GridReport.freshnessNanos + 1, isWindowOnScreen: true))
    XCTAssertEqual(GridReport.freshnessNanos, 2 * second)
  }

  /// A minimized, closed or fully covered workspace window draws nothing Chase can see.
  func testAReportCountsForNothingWhileItsWindowIsOffScreen() {
    XCTAssertNil(report(at: 10).drawn(nowNanos: 10 * second, isWindowOnScreen: false))
  }

  // MARK: Shown while CommandOS is frontmost

  /// Review 2026-09-30: macOS hides an app's notifications while it is frontmost unless its delegate
  /// asks. Waiting alerts are posted only for unseen panes, so they must show then (silently).
  func testWaitingAlertsShowWhileFrontmost() {
    XCTAssertTrue(WaitingAlertPolicy.showsWhileFrontmost(WaitingAlertPolicy.categoryIdentifier))
    XCTAssertEqual(WaitingAlertPolicy.categoryIdentifier, "commandos.waiting-alert")
    for category in ["", "commandos.agent-notice", "commandos.usage-alert"] {
      XCTAssertFalse(WaitingAlertPolicy.showsWhileFrontmost(category), category)
    }
  }
}
