import XCTest
@testable import SessionAllocation

/// Plan S4 #3: hand off early at 5-hour ≥ 90 %, weekly ≥ 95 % or the model's bucket ≥ 95 %, from an
/// exact reading, with a target that has room; once per window per agent; Not Now holds for the
/// window. PF2: offered (a button) by default, automatic only as a setting, within A15's bounds. A1: a
/// limit-blocked session belongs to the limit path.
final class PreemptiveHandoffRuleTests: XCTestCase {
  private typealias F = LimitFixtures
  private let fiveHourReset = F.t0 + 2 * 3_600
  private let weeklyReset = F.t0 + 4 * 86_400

  func testUnlabelledCodexReceiptUsesTheExistingNumericToleranceAndAccount() {
    let known = UsageWindowKey(subscription: .codexPersonal, window: .weekly, resetsAt: weeklyReset)
    for (drift, matches) in [(-1801.0, false), (-1800, true), (0, true), (1800, true), (1801, false)] {
      let other = UsageWindowKey(subscription: .codexPersonal, window: .unknown, resetsAt: weeklyReset.addingTimeInterval(drift))
      XCTAssertEqual(known.isSameUnlabelledCodexReset(as: other), matches)
      XCTAssertEqual(other.isSameUnlabelledCodexReset(as: known), matches)
      XCTAssertFalse(known.isSameWindow(as: other))
    }
    for other in [
      UsageWindowKey(subscription: .codexPersonal, window: .fiveHour, resetsAt: weeklyReset),
      UsageWindowKey(subscription: .codexPersonal, window: .unknown, resetsAt: nil),
      UsageWindowKey(subscription: .codexWork, window: .unknown, resetsAt: weeklyReset),
      UsageWindowKey(subscription: .claudePersonal, window: .unknown, resetsAt: weeklyReset),
    ] {
      XCTAssertFalse(known.isSameUnlabelledCodexReset(as: other))
    }
  }

  private func quota(
    fiveHour: Double? = 0.50, weekly: Double = 0.50, perModel: [String: Double] = [:],
    freshness: QuotaFreshness = .exact, fiveHourReset: Date? = nil
  ) -> LaunchQuota {
    F.quota(
      .claudePersonal, fiveHour: fiveHour, weekly: weekly, perModel: perModel, freshness: freshness,
      fiveHourReset: fiveHourReset ?? self.fiveHourReset, weeklyReset: weeklyReset)
  }

  private func evaluate(
    _ quota: LaunchQuota?, mode: PreemptiveHandoffMode = LimitDefaults.preemptiveMode,
    target: FailoverTarget? = F.target(), isUsageOn: Bool = true, isLimitBlocked: Bool = false,
    automaticMove: MoveAllowance = .allowed, history: PreemptiveHistory = PreemptiveHistory(),
    model: String = "claude-opus-5-5", now: Date = F.t0, session: Subscription = .claudePersonal
  ) -> PreemptiveEvaluation {
    PreemptiveHandoffRule(mode: mode).evaluate(
      session: session, sessionModel: model, quota: quota, isUsageOn: isUsageOn,
      isLimitBlocked: isLimitBlocked, target: F.choice(target), automaticMove: automaticMove,
      accounts: F.twoAccounts, history: history, now: now)
  }

  private func offer(_ verdict: PreemptiveVerdict) -> PreemptiveOffer? {
    switch verdict {
    case .offer(let offer), .handOffAtNextPause(let offer): offer
    default: nil
    }
  }

  /// ⟲ The lines are inclusive: 90 % of 5 hours, 95 % of the week, 95 % of the model's bucket.
  func testEachLineTripsAtItsValue() throws {
    let fiveHour = try XCTUnwrap(offer(evaluate(quota(fiveHour: 0.90)).verdict))
    XCTAssertEqual(fiveHour.trigger.reason, "Claude 5-hour usage 90%")
    XCTAssertEqual(evaluate(quota(fiveHour: 0.899)).verdict, .quiet(.belowThresholds))
    let weekly = try XCTUnwrap(offer(evaluate(quota(weekly: 0.95)).verdict))
    XCTAssertEqual(weekly.trigger.reason, "Claude weekly usage 95%")
    XCTAssertEqual(evaluate(quota(weekly: 0.949)).verdict, .quiet(.belowThresholds))
    let opus = offer(evaluate(quota(perModel: ["opus": 0.95])).verdict)
    XCTAssertEqual(try XCTUnwrap(opus).trigger.reason, "Claude Opus usage 95%")
    XCTAssertEqual(evaluate(quota(perModel: ["opus": 0.95]), model: "gpt-6-sol").verdict, .quiet(.belowThresholds))
  }

  /// ⟲ PF2: the default offers a button; nothing moves on its own. The agent writes its own handoff.
  func testTheDefaultOffersAndNeverMovesOnItsOwn() throws {
    XCTAssertEqual(LimitDefaults.preemptiveMode, .offer)
    let verdict = evaluate(quota(fiveHour: 0.91)).verdict
    guard case .offer(let offer) = verdict else { return XCTFail("expected an offer, got \(verdict)") }
    XCTAssertEqual(offer.handoff, .agentWritten)
    XCTAssertEqual(offer.bannerText(isAutomatic: false), "Claude is near its 5-hour limit.")
  }

  /// ⟲ Automatic (a setting): rotation pending at the next pause; `MoveBudget` turns it into an offer.
  func testAutomaticModeMovesAtTheNextPauseWithinTheBounds() throws {
    let verdict = evaluate(quota(fiveHour: 0.91), mode: .automatic).verdict
    guard case .handOffAtNextPause(let offer) = verdict else { return XCTFail("got \(verdict)") }
    XCTAssertEqual(
      offer.bannerText(isAutomatic: true), "Claude is near its 5-hour limit — handing off to Codex at the next pause.")
    let bounded = evaluate(
      quota(fiveHour: 0.91), mode: .automatic, automaticMove: .refused(.dailyBound(used: 2, limit: 2))).verdict
    guard case .offer(let held) = bounded else { return XCTFail("got \(bounded)") }
    XCTAssertEqual(held.note, "This session already moved 2 of 2 times today, so it waits.")
  }

  /// ⟲ No target with room: nothing to offer; the refusals come along for the picker.
  func testNoTargetMeansNoOffer() {
    let refused = FailoverTargetChoice(target: nil, assessments: [
      TargetAssessment(subscription: .codexPersonal, name: "Codex", model: "gpt-6-sol", refusal: .usageStale),
    ])
    let verdict = PreemptiveHandoffRule().evaluate(
      session: .claudePersonal, sessionModel: "opus", quota: quota(fiveHour: 0.95), isUsageOn: true,
      isLimitBlocked: false, target: refused, automaticMove: .allowed, accounts: F.twoAccounts,
      history: PreemptiveHistory(), now: F.t0).verdict
    guard case .noTarget(let trigger, let refusals) = verdict else { return XCTFail("got \(verdict)") }
    XCTAssertEqual(trigger.percent, 95)
    XCTAssertEqual(refusals, ["Codex: usage is out of date"])
  }

  /// ⟲ Only an exact reading moves a session: stale, unknown, missing or off usage stays quiet.
  func testOnlyAnExactReadingTrips() {
    XCTAssertEqual(evaluate(quota(fiveHour: 0.99, freshness: .stale)).verdict, .quiet(.noExactUsage))
    XCTAssertEqual(evaluate(quota(fiveHour: 0.99, freshness: .unknown)).verdict, .quiet(.noExactUsage))
    XCTAssertEqual(evaluate(nil).verdict, .quiet(.noExactUsage))
    XCTAssertEqual(evaluate(quota(fiveHour: 0.99), isUsageOn: false).verdict, .quiet(.usageOff))
    XCTAssertEqual(evaluate(quota(fiveHour: 0.99), mode: .off).verdict, .quiet(.off))
  }

  /// ⟲ A1: a session that already hit its limit gets no early-handoff request.
  func testALimitBlockedSessionIsLeftToTheLimitPath() {
    XCTAssertEqual(evaluate(quota(fiveHour: 0.99), isLimitBlocked: true).verdict, .quiet(.limitBlocked))
  }

  /// ⟲ Once per window: after the offer is recorded, the same window is handled — that is also how
  /// Not Now holds. The next window (a new reset) asks again.
  func testOncePerWindowAndNotNowHoldsForTheWindow() throws {
    let first = evaluate(quota(fiveHour: 0.91))
    let trigger = try XCTUnwrap(offer(first.verdict)).trigger
    let history = first.history.recording(trigger)
    XCTAssertEqual(evaluate(quota(fiveHour: 0.97), history: history, now: F.t0 + 600).verdict, .handled)
    let nextWindow = evaluate(
      quota(fiveHour: 0.92, fiveHourReset: fiveHourReset + 5 * 3_600), history: history, now: fiveHourReset + 60)
    XCTAssertNotNil(offer(nextWindow.verdict))
  }

  /// ⟲ Review F3: a window handled on Claude does not hold the same window on Codex after the session
  /// moved there — its new account starts with nothing handled.
  func testAHandledWindowOnOneAccountDoesNotHoldAnother() throws {
    let first = evaluate(quota(fiveHour: 0.91))
    let history = first.history.recording(try XCTUnwrap(offer(first.verdict)).trigger)
    let codexQuota = F.quota(
      .codexPersonal, fiveHour: 0.91, weekly: 0.50, fiveHourReset: fiveHourReset, weeklyReset: weeklyReset)
    let claudeTarget = F.target(.claudePersonal, name: "Claude", model: "opus")
    let onCodex = evaluate(
      codexQuota, target: claudeTarget, history: history, model: "gpt-6-sol", session: .codexPersonal)
    XCTAssertEqual(try XCTUnwrap(offer(onCodex.verdict)).trigger.reason, "Codex 5-hour usage 91%")
  }

  /// A provider that reports the same reset a few seconds apart is still one window.
  func testAResetThatWobblesIsTheSameWindow() throws {
    let first = evaluate(quota(fiveHour: 0.91))
    let history = first.history.recording(try XCTUnwrap(offer(first.verdict)).trigger)
    XCTAssertEqual(
      evaluate(quota(fiveHour: 0.93, fiveHourReset: fiveHourReset + 3), history: history).verdict, .handled)
  }

  /// A newly tripped window is asked about even while another one is held.
  func testANewlyTrippedWindowIsAskedAbout() throws {
    let first = evaluate(quota(fiveHour: 0.91))
    let history = first.history.recording(try XCTUnwrap(offer(first.verdict)).trigger)
    let both = try XCTUnwrap(offer(evaluate(quota(fiveHour: 0.93, weekly: 0.96), history: history).verdict))
    XCTAssertEqual(both.trigger.windows.map(\.window), [.weekly])
  }

  /// A bucket with no reset time is held until it reads below its line; its next crossing asks again.
  func testABucketWithNoResetIsHeldUntilItDrops() throws {
    let first = evaluate(quota(perModel: ["opus": 0.96]))
    let history = first.history.recording(try XCTUnwrap(offer(first.verdict)).trigger)
    XCTAssertEqual(evaluate(quota(perModel: ["opus": 0.97]), history: history).verdict, .handled)
    let dropped = evaluate(quota(perModel: ["opus": 0.20]), history: history)
    XCTAssertEqual(dropped.verdict, .quiet(.belowThresholds))
    XCTAssertNotNil(offer(evaluate(quota(perModel: ["opus": 0.96]), history: dropped.history).verdict))
  }

  /// A window whose reset already passed is over: its number does not trip the rule.
  func testAnEndedWindowDoesNotTrip() {
    XCTAssertEqual(
      evaluate(quota(fiveHour: 0.99, fiveHourReset: F.t0 - 1)).verdict, .quiet(.belowThresholds))
  }

  /// Codex Pro has no 5-hour window: a 5-hour number without the window is no reading to trip on.
  func testAPlanWithNoFiveHourWindowTripsOnItsWeekOnly() {
    let facts = QuotaFacts(
      subscription: .claudePersonal, fiveHourFraction: 0.99, weeklyFraction: 0.50, freshness: .exact,
      observedAt: F.t0)
    let pro = LaunchQuota(facts: facts, hasFiveHourWindow: false, hasWeeklyWindow: true)
    XCTAssertEqual(evaluate(pro).verdict, .quiet(.belowThresholds))
  }
}
