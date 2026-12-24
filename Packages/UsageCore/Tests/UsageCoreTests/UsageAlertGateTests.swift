import SessionAllocation
import XCTest
@testable import UsageCore

/// S3.3 — opt-in threshold notifications: off by default (Q3), and at most one per (account, window,
/// threshold) every 30 min, even when the tracker repeats itself on odd data.
final class UsageAlertGateTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_790_623_320)

  private func alert(
    _ subscription: Subscription = .claudePersonal, _ window: UsageWindowKind = .fiveHour, threshold: Int = 90,
    used: Double = 91, windowMinutes: Int? = nil
  ) -> ThresholdAlert {
    ThresholdAlert(
      subscription: subscription, window: window, threshold: threshold, usedPercent: used, windowMinutes: windowMinutes)
  }

  /// ⟲ Q3: notifications are off until Chase turns them on, and the choice is remembered.
  func testOptInIsOffByDefaultAndRemembered() throws {
    let suite = try TestDefaults("UsageAlertGateTests")
    defer { suite.remove() }
    let defaults = suite.defaults
    XCTAssertFalse(UsageAlertOptIn(defaults: defaults).isEnabled)
    UsageAlertOptIn(defaults: defaults).isEnabled = true
    XCTAssertTrue(UsageAlertOptIn(defaults: defaults).isEnabled)
  }

  /// ⟲ Not opted in: nothing is posted.
  func testNothingPostsWhileOptedOut() {
    var gate = UsageAlertGate()
    XCTAssertNil(gate.admit(alert(), isOptedIn: false, now: start))
  }

  /// ⟲ Opted in: one notification, with the account, threshold, and window in its text.
  func testOptedInPostsWithReadableText() {
    var gate = UsageAlertGate()
    let posted = gate.admit(alert(used: 91.4), isOptedIn: true, now: start)
    XCTAssertEqual(
      posted,
      UsageAlertNotification(
        identifier: "usage-claude-personal-5h-90", title: "Claude · Personal usage at 90%",
        body: "5-hour window: 91% used"))
    XCTAssertEqual(
      gate.admit(alert(.codexPersonal, .weekly, threshold: 75, used: 76), isOptedIn: true, now: start)?.body,
      "Weekly window: 76% used")
    XCTAssertEqual(
      gate.admit(
        alert(.claudePersonal, .model("fable", .weekly), threshold: 75, used: 80, windowMinutes: 10_080),
        isOptedIn: true, now: start),
      UsageAlertNotification(
        identifier: "usage-claude-personal-model-fable-week-75", title: "Claude · Personal usage at 75%",
        body: "Fable weekly: 80% used"))
  }

  /// ⟲ Review round 2: one bucket's 5h and weekly windows alert apart. A Spark 5h alert is not held
  /// back by a Spark weekly alert's cooldown, and never replaces it (its own identifier).
  func testABucketsFiveHourAndWeeklyWindowsAlertApart() {
    var gate = UsageAlertGate()
    let weekly = gate.admit(
      alert(.codexPersonal, .model("spark", .weekly), threshold: 75, used: 76, windowMinutes: 10_080),
      isOptedIn: true, now: start)
    let fiveHour = gate.admit(
      alert(.codexPersonal, .model("spark", .fiveHour), threshold: 75, used: 76, windowMinutes: 300),
      isOptedIn: true, now: start.addingTimeInterval(5 * 60))
    XCTAssertEqual(weekly?.identifier, "usage-codex-personal-model-spark-week-75")
    XCTAssertEqual(fiveHour?.identifier, "usage-codex-personal-model-spark-5h-75")
  }

  /// ⟲ A model bucket is named by its own window, the same way the hover names it: a Codex model
  /// limit can be a 5-hour window ("Spark 5h"), never mislabelled "weekly".
  func testModelAlertNamesItsWindowLikeTheHover() {
    var gate = UsageAlertGate()
    XCTAssertEqual(
      gate.admit(alert(.codexPersonal, .model("spark", .fiveHour), windowMinutes: 300), isOptedIn: true, now: start)?.body,
      "Spark 5h: 91% used")
    // The hover line ("Spark 5h 91%") and the alert body ("Spark 5h: 91% used") name the window alike.
    for minutes in [nil, 300, 1_440, 10_080] as [Int?] {
      let state = UsageState.fresh(
        UsageReading(
          plan: nil, fiveHour: nil, weekly: UsageWindow(usedPercent: 1),
          perModel: ["spark": UsageWindow(usedPercent: 91, windowMinutes: minutes)], observedAt: start, source: .live))
      let account = AccountUsage(
        subscription: .codexPersonal, state: state,
        quota: QuotaFactsMapper.map(state, subscription: .codexPersonal, now: start), isRefreshing: false)
      let hover = UsageRowModel(account: account, now: start).detail.first { $0.hasPrefix("Spark ") }
      var gate = UsageAlertGate()
      let body = gate.admit(
        alert(.codexPersonal, .model("spark", nil), windowMinutes: minutes), isOptedIn: true, now: start)?.body
      XCTAssertEqual(
        body?.replacingOccurrences(of: ": 91% used", with: ""), hover?.replacingOccurrences(of: " 91%", with: ""),
        "window minutes: \(String(describing: minutes))")
    }
  }

  /// ⟲ Usage alerts show even while CommandOS is frontmost (team-lead ruling 2026-09-29: Chase lives
  /// in CommandOS; the alerts are opt-in and rate-limited). They carry their own category, and the
  /// rule claims only that one: waiting alerts (no category) keep the default.
  func testOnlyTheUsageAlertCategoryShowsWhileFrontmost() {
    XCTAssertEqual(UsageAlertNotification.categoryIdentifier, "commandos.usage-alert")
    XCTAssertTrue(UsageAlertNotification.showsWhileFrontmost("commandos.usage-alert"))
    XCTAssertFalse(UsageAlertNotification.showsWhileFrontmost(""))
    XCTAssertFalse(UsageAlertNotification.showsWhileFrontmost("commandos.agent-notice"))
  }

  /// ⟲ A repeat of the same (account, window, threshold) inside 30 min is dropped; after it, it posts.
  func testCooldownDropsRepeatsForThirtyMinutes() {
    var gate = UsageAlertGate()
    XCTAssertNotNil(gate.admit(alert(), isOptedIn: true, now: start))
    XCTAssertNil(gate.admit(alert(), isOptedIn: true, now: start.addingTimeInterval(60)))
    XCTAssertNil(gate.admit(alert(), isOptedIn: true, now: start.addingTimeInterval(30 * 60 - 1)))
    XCTAssertNotNil(gate.admit(alert(), isOptedIn: true, now: start.addingTimeInterval(30 * 60)))
  }

  /// ⟲ The cooldown is per (account, window, threshold): other keys still post at once.
  func testCooldownIsPerAccountWindowAndThreshold() {
    var gate = UsageAlertGate()
    XCTAssertNotNil(gate.admit(alert(), isOptedIn: true, now: start))
    XCTAssertNotNil(gate.admit(alert(threshold: 75, used: 91), isOptedIn: true, now: start))
    XCTAssertNotNil(gate.admit(alert(.claudePersonal, .weekly), isOptedIn: true, now: start))
    XCTAssertNotNil(gate.admit(alert(.codexPersonal), isOptedIn: true, now: start))
  }

  /// ⟲ An alert dropped while opted out does not start a cooldown: turning alerts on right after
  /// still lets the next one through.
  func testDroppedWhileOptedOutDoesNotStartCooldown() {
    var gate = UsageAlertGate()
    XCTAssertNil(gate.admit(alert(), isOptedIn: false, now: start))
    XCTAssertNotNil(gate.admit(alert(), isOptedIn: true, now: start.addingTimeInterval(60)))
  }

  /// ⟲ The reviewer's case: a window whose reset flips null → known makes the tracker fire the same
  /// threshold twice. The gate posts it once.
  func testNullToKnownResetFlipPostsOnce() {
    var tracker = ThresholdTracker()
    var gate = UsageAlertGate()
    let reset = start.addingTimeInterval(3_600)
    func reading(_ resetsAt: Date?, at offset: TimeInterval) -> UsageState {
      .fresh(
        UsageReading(
          plan: "max", fiveHour: UsageWindow(usedPercent: 91, resetsAt: resetsAt), weekly: UsageWindow(usedPercent: 10),
          observedAt: start.addingTimeInterval(offset), source: .live))
    }
    var fired: [ThresholdAlert] = []
    var posted: [UsageAlertNotification] = []
    for (index, state) in [reading(nil, at: 0), reading(reset, at: 300)].enumerated() {
      for alert in tracker.alerts(for: state, subscription: .claudePersonal) {
        fired.append(alert)
        if let notification = gate.admit(alert, isOptedIn: true, now: start.addingTimeInterval(Double(index) * 300)) {
          posted.append(notification)
        }
      }
    }
    XCTAssertEqual(
      fired.map(\.threshold), [90, 90],
      "precondition: the tracker repeats itself on this data; if it no longer does, find a new repeat")
    XCTAssertEqual(posted.map(\.identifier), ["usage-claude-personal-5h-90"])
  }
}
