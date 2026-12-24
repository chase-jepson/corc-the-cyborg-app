import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// #86 I8: a relaunch during a limit wait — Corc quit, crashed or updated, the Mac restarted, or the pane's own CLI ended, and
/// the owner relaunched the same conversation. The new pane's watch takes back what the old one carried
/// (`LimitWatchPane.carriedWait`, `adopting`): the banner, the stale path, the dismissal, the give-up and the resumed resets. Corc
/// types nothing after a relaunch: the owner resumes. Words are today's; none are new.
final class LimitWatchRelaunchTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  /// A Codex pane at its weekly limit, both switches on: Corc would type at the reset.
  private func codexLimited(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    return pane
  }

  /// The pane's CLI exits with its wait; the same conversation is relaunched at `date`, its saved wait taken back.
  private func relaunched(_ pane: Harness, at date: Date) throws {
    let carried = try XCTUnwrap(pane.watch.carriedWait, "the wait the App saved before the exit")
    pane.exits()
    XCTAssertFalse(pane.watch.isWaiting, "the exit ends the old pane's wait")
    pane.relaunch(carrying: carried, at: date)
  }

  /// #86 LOW-B: a reset-bearing wait remains adoptable while Corc is open, but its old banner ends at the
  /// saved wait's actual expiry, not a day after the file was written or the pane relaunched.
  func testExpiredAdoptedBannerClearsAtTheResetBasedBoundary() throws {
    let pane = codexLimited {
      $0.policy = .ask
      $0.isUsageOn = true
    }
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    let expiry = Harness.weeklyResetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    XCTAssertEqual(carried.hit.resetsAt, Harness.weeklyResetAt)
    try relaunched(pane, at: expiry.addingTimeInterval(-1))
    XCTAssertNotNil(pane.banner)
    pane.tick(at: expiry)
    XCTAssertTrue(pane.watch.isAdopted)
    XCTAssertEqual(pane.watch.carriedWait, carried)
    XCTAssertNil(pane.banner, "the adopted wait still runs, but its expired banner has no CTA")
    pane.ticks(for: 60)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// With no known reset, expiry uses the hit time. A fresh report after expiry gets its own visible banner.
  func testExpiredAdoptedBannerWithoutResetYieldsToAFreshLimit() throws {
    let pane = Harness(.codexPersonal)
    pane.policy = .ask
    pane.isUsageOn = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: nil)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertNil(carried.hit.resetsAt)
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry.addingTimeInterval(-1))
    XCTAssertTrue(pane.watch.isAdopted)
    XCTAssertNotNil(pane.banner)
    pane.tick(at: expiry)
    XCTAssertNil(pane.banner)
    pane.tick(at: expiry.addingTimeInterval(60))
    XCTAssertNil(pane.banner)
    pane.failsOnTheLimit(window: .weekly, resetsAt: expiry.addingTimeInterval(3_600))
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertNotNil(pane.banner, "the new limit is independent of the expired adopted wait")
  }

  /// An ordinary later failed turn has its own status; expiry cannot hide it with the old limit.
  func testExpiredAdoptionDoesNotHideAnIndependentFailedTurnBanner() throws {
    let pane = Harness(.codexPersonal)
    pane.policy = .ask
    pane.isUsageOn = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: nil)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry)
    XCTAssertNil(pane.banner)
    pane.send(.turnFailed(TurnFailure(error: "another error", kind: .other)))
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertEqual(pane.banner?.text, "The last turn ended with an error — type in the pane to retry.")
  }

  /// A draft typed before the hit still holds the adopted wait's write decision after its banner expires.
  func testExpiredAdoptionRetainsThePreHitDraftGuard() throws {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    pane.advance(to: Harness.hitAt.addingTimeInterval(-10))
    pane.ownerTypes()
    pane.advance(to: Harness.hitAt)
    pane.failsOnTheLimit(window: .weekly, resetsAt: nil)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertNotNil(carried.ownerInputAt)
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry)
    let warning = try XCTUnwrap(pane.banner)
    guard case .limit(_, _, _, _, let notes) = warning.detail.kind else {
      return XCTFail("the retained draft still needs the owner's attention")
    }
    XCTAssertEqual(notes, [.continueGaveUp(.continueLine)])
    XCTAssertTrue(pane.watch.isAdopted)
    XCTAssertEqual(pane.watch.carriedWait?.ownerInputAt, carried.ownerInputAt)
    XCTAssertEqual(pane.watch.carriedWait?.isLeftToOwner, true)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  func testExpiredAdoptionRetainsGiveUpAndDismissal() throws {
    let pane = codexLimited { $0.continueHold = .pane(why: "You typed in this session.") }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait))
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertNotNil(carried.gaveUp)
    pane.dismiss()
    let dismissed = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertNotNil(dismissed.dismissedStale)
    let expiry = Harness.weeklyResetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.watch.carriedWait?.gaveUp, dismissed.gaveUp)
    XCTAssertEqual(pane.watch.carriedWait?.dismissedStale, dismissed.dismissedStale)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// The public update still rejects an older failed-turn report. A genuinely fresh report can
  /// replace adoption and take Keep working's normal automatic move path.
  func testExpiredAdoptionRejectsOlderReportThenFreshReportCanHandOff() throws {
    let pane = Harness(.codexPersonal)
    pane.policy = .keepWorking
    pane.isUsageOn = true
    pane.canHandOffAutomatically = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: nil)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    pane.target = Harness.claudeTarget
    try relaunched(pane, at: expiry)
    let manualOffer = try XCTUnwrap(pane.banner)
    XCTAssertTrue(manualOffer.buttons.contains { $0.action == .handOffNow })
    XCTAssertTrue(pane.handOffs.isEmpty)

    let older = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: nil,
      observedAt: carried.hit.observedAt.addingTimeInterval(-1))
    let signal = AgentSignal(generation: 1, at: older.observedAt,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(older))))
    let rejected = pane.watch.updating(with: [.signal(signal)], facts: pane.facts)
    XCTAssertTrue(rejected.watch.isAdopted)
    XCTAssertNil(rejected.effects.newLimitHit)
    XCTAssertNil(rejected.effects.handOff)
    XCTAssertEqual(rejected.effects.banner, .show(manualOffer))

    pane.advance(by: 60)
    pane.failsOnTheLimit(window: .weekly, resetsAt: expiry.addingTimeInterval(3_600))
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertNotNil(pane.banner)
    XCTAssertEqual(pane.handOffs, [Harness.claudeTarget])
  }

  /// Dropping the whole saved wait would also drop its spent reset. A retry before R can spend R,
  /// then fail without a reset; that second wait expires while R is still ahead.
  func testExpiredAdoptionKeepsSpentResetForFreshSameRButNotADistinctReset() throws {
    let pane = codexLimited { $0.isUsageOn = true }
    let reset = Harness.weeklyResetAt
    pane.advance(by: 60)
    pane.send(.promptSubmitted(promptID: "retry", markers: []))
    pane.failsOnTheLimit(window: .weekly, resetsAt: nil)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertNil(carried.hit.resetsAt)
    XCTAssertEqual(carried.resumed.count, 1, "the first R was spent by the owner's retry")
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    XCTAssertLessThan(expiry, reset)
    try relaunched(pane, at: expiry)
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.watch.carriedWait?.resumed, carried.resumed)

    pane.advance(by: 60)
    pane.failsOnTheLimit(window: .weekly, resetsAt: reset)
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertNotNil(pane.banner, "a fresh same-R limit is visible")
    pane.tick(at: reset.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 0, "the carried R still prevents a second typed resume")

    let distinct = Harness(.codexPersonal)
    distinct.codexWritesEnabled = true
    distinct.ranOneTurn()
    distinct.relaunch(carrying: carried, at: expiry)
    let anotherReset = reset.addingTimeInterval(2 * 3_600)
    distinct.advance(by: 60)
    distinct.failsOnTheLimit(window: .weekly, resetsAt: anotherReset)
    XCTAssertNotNil(distinct.banner)
    distinct.tick(at: anotherReset.addingTimeInterval(60))
    XCTAssertEqual(distinct.typedContinues, 1, "a distinct reset retains its normal single write")

    let dropped = Harness(.codexPersonal)
    dropped.codexWritesEnabled = true
    dropped.ranOneTurn()
    dropped.relaunch(carrying: nil, at: expiry)
    dropped.advance(by: 60)
    dropped.failsOnTheLimit(window: .weekly, resetsAt: reset)
    dropped.tick(at: reset.addingTimeInterval(60))
    XCTAssertEqual(dropped.typedContinues, 1, "dropping adoption would wrongly type for spent R")
  }

  // MARK: Codex

  /// ⟲ The relaunched pane shows the same limit at once and types one "continue" at the wait's own due time, its clearance naming the limit the
  /// relaunched pane's records never show; never twice.
  func testARelaunchedCodexPaneTypesOnceAfterTheReset() throws {
    let pane = codexLimited()
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    let reported = try XCTUnwrap(pane.watch.carriedWait?.reported)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertTrue(pane.watch.isAdopted)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(59))
    XCTAssertEqual(pane.typedContinues, 0, "never before the reset plus its jitter")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(pane.continueDues, [Harness.weeklyResetAt.addingTimeInterval(60)])
    XCTAssertEqual(pane.relaunchedLimits, [reported], "the CLI's own report")
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Typing “continue”…")
    XCTAssertNil(pane.watch.carriedWait, "planned: nothing is saved to type again")
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 1, "at most once per reset")
  }

  /// ⟲ The typed "continue" recorded: "continued", banner and notice, as at a live limit; the turn it starts ends the adopted wait.
  func testATypedContinueAfterARelaunchSaysContinued() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    let notices = pane.notices.count
    pane.continueOutcome(failure: nil)
    XCTAssertEqual(pane.banner?.text, "Codex continued at 9:01 AM.")
    XCTAssertEqual(pane.notices.count, notices + 1)
    XCTAssertEqual(pane.notices.last?.title, "Codex Personal: continued")
    pane.send(.turnStarted(turnID: "t-continue"))
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ M2: the newest setting wins (CT-270): Ask me after the relaunch types nothing, and the banner leaves the resume to the owner.
  func testAskMeAfterTheRelaunchTypesNothing() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.policy = .ask
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
  }

  /// ⟲ P11b: a wait that began under Ask me is the owner's, before a relaunch and after it, whatever the setting says now.
  func testAWaitBegunUnderAskMeNeverTypesAfterARelaunch() throws {
    let pane = codexLimited { $0.policy = .ask }
    pane.policy = .waitAndResume
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ M3: relaunched past the pane wait (the due time plus 10 minutes): the owner resumes, in today's words, though the pane could take it.
  func testARelaunchPastThePaneWaitGivesUpInTodaysWords() throws {
    let pane = codexLimited()
    let due = Harness.weeklyResetAt.addingTimeInterval(60)
    try relaunched(pane, at: due.addingTimeInterval(LimitDefaults.continuePaneWait))
    XCTAssertEqual(
      pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc stopped waiting to type “continue”. Continue by hand.")
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ Relaunched inside the pane wait: it still types, once.
  func testARelaunchInsideThePaneWaitStillTypesOnce() throws {
    let pane = codexLimited()
    let due = Harness.weeklyResetAt.addingTimeInterval(60)
    try relaunched(pane, at: due.addingTimeInterval(LimitDefaults.continuePaneWait - 60))
    XCTAssertEqual(pane.typedContinues, 1)
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// ⟲ The time Corc was down counts as the pane wait: a relaunch 5 minutes past the due time onto a pane that can't take it gives up 10 minutes past the
  /// due time, not 10 minutes past the relaunch.
  func testTheDowntimeCountsAsThePaneWait() throws {
    let pane = codexLimited()
    let due = Harness.weeklyResetAt.addingTimeInterval(60)
    pane.continueHold = .pane(why: "You typed in this session.")
    try relaunched(pane, at: due.addingTimeInterval(300))
    pane.tick(at: due.addingTimeInterval(LimitDefaults.continuePaneWait - 1))
    XCTAssertFalse(pane.banner?.text.contains("stopped waiting") ?? true)
    pane.tick(at: due.addingTimeInterval(LimitDefaults.continuePaneWait))
    XCTAssertTrue(pane.banner?.text.contains("Corc stopped waiting to type “continue”. Continue by hand.") ?? false)
    pane.continueHold = nil
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ M6 (I14): Corc typed for this reset, and the same window came back (a reset within 30 minutes of it): the relaunched pane types nothing for it.
  func testASpentResetIsNotTypedAgainAfterARelaunch() throws {
    let pane = codexLimited()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    pane.continueOutcome(failure: nil)
    pane.advance(by: 30)
    let again = Harness.weeklyResetAt.addingTimeInterval(600)
    pane.failsOnTheLimit(window: .weekly, resetsAt: again)
    try relaunched(pane, at: Harness.weeklyResetAt.addingTimeInterval(620))
    pane.tick(at: again.addingTimeInterval(60))
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 1, "never twice for one reset, across a relaunch too")
  }

  /// ⟲ CT-270: under Ask me the owner clicked Do Nothing, then went back to Wait and resume: after the relaunch the banner stays down, and the reset still
  /// gets its one "continue" (the newest setting wins).
  func testDoNothingThenWaitAndResumeTypesOnceAfterARelaunch() throws {
    let pane = codexLimited()
    pane.policy = .ask
    pane.tick(at: Harness.hitAt.addingTimeInterval(30))
    pane.dismiss()
    pane.policy = .waitAndResume
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertNil(pane.banner)
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ With nothing saved (today), the relaunched pane knows no wait: no banner.
  func testWithNothingSavedTheRelaunchedPaneKnowsNoWait() {
    let pane = codexLimited()
    pane.exits()
    pane.relaunch(carrying: nil, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertNil(pane.banner)
    XCTAssertFalse(pane.watch.isWaiting)
  }

  /// ⟲ The owner's prompt in the relaunched pane ends the adopted wait: the banner goes, and nothing is carried any more.
  func testAnOwnersPromptEndsTheAdoptedWait() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.advance(by: 30)
    pane.send(.turnStarted(turnID: "t-owner"))
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertNil(pane.watch.carriedWait)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ M9: a limit the relaunched pane reports is a wait of its own, with the CLI's new reset — never merged into the old one.
  func testANewLimitAfterTheRelaunchStartsAFreshWait() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    let newReset = Harness.weeklyResetAt.addingTimeInterval(2 * 3_600)
    // A turn the relaunched pane runs with no prompt seen (a goal's own) fails on the limit.
    pane.advance(to: Harness.hitAt.addingTimeInterval(700))
    pane.failsOnTheLimit(window: .weekly, resetsAt: newReset)
    XCTAssertFalse(pane.watch.isAdopted)
    XCTAssertEqual(pane.watch.hit?.resetsAt, newReset)
    XCTAssertEqual(pane.watch.hit?.observedAt, Harness.hitAt.addingTimeInterval(700))
    XCTAssertEqual(pane.limitHits.count, 2, "a new limit, told as one")
  }

  /// ⟲ M6: the resets already resumed carry across the relaunch with the wait (I14). Corc typed for this reset, and the same limit came
  /// back: the new wait owes no second one, and neither does the relaunched pane's.
  func testAnAdoptedWaitCarriesItsResumedResets() throws {
    let pane = codexLimited()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    pane.continueOutcome(failure: nil)
    pane.advance(by: 30)
    pane.failsOnTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    let before = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertEqual(before.resumed.count, 1, "the spent reset is carried")
    try relaunched(pane, at: pane.now.addingTimeInterval(60))
    XCTAssertEqual(pane.watch.carriedWait?.resumed, before.resumed, "and taken back")
  }

  /// ⟲ The wait's own due time carries across the relaunch: the same jitter, the same first busy look.
  func testAnAdoptedWaitKeepsItsDueTime() throws {
    let pane = codexLimited { $0.jitterUnit = 0.5 }
    let before = try XCTUnwrap(pane.watch.carriedWait)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    let after = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertEqual(after.pending.continueDue, Harness.weeklyResetAt.addingTimeInterval(90))
    XCTAssertEqual(after.pending, before.pending)
  }

  /// ⟲ A wait whose pane wait gave up stays given up after the relaunch, in today's words.
  func testAWaitThatGaveUpStaysGivenUp() throws {
    let pane = codexLimited { $0.continueHold = .pane(why: "You typed in this session.") }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait))
    let gaveUp = "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc stopped waiting to type “continue”. Continue by hand."
    XCTAssertEqual(pane.banner?.text, gaveUp)
    try relaunched(pane, at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait + 60))
    XCTAssertEqual(pane.banner?.text, gaveUp)
    pane.continueHold = nil
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ Do Nothing stays down across the relaunch.
  func testDoNothingStaysDownAfterARelaunch() throws {
    let pane = codexLimited { $0.policy = .ask }
    pane.dismiss()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertNil(pane.banner)
    pane.ticks(for: 600)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ Q2: Keep working never hands an adopted wait off on its own; Hand Off stays a button.
  func testKeepWorkingAfterTheRelaunchHandsNothingOff() throws {
    let pane = codexLimited {
      $0.policy = .keepWorking
      $0.isUsageOn = true
      $0.canHandOffAutomatically = true
    }
    XCTAssertTrue(pane.handOffs.isEmpty, "no account had room at the hit")
    pane.target = Harness.claudeTarget
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.ticks(for: 600)
    XCTAssertTrue(pane.handOffs.isEmpty)
    XCTAssertEqual(pane.banner?.buttons, [AutomationBannerButton("Hand Off to Claude Now", action: .handOffNow)])
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ The adopted wait tells no one again: no notice, no recorder look, no new limit for the arbiter.
  func testAnAdoptedWaitNotifiesNothingAgain() throws {
    let pane = codexLimited()
    let (notices, looks, hits) = (pane.notices.count, pane.limitRecordings, pane.limitHits.count)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.ticks(for: 600)
    XCTAssertEqual(pane.notices.count, notices)
    XCTAssertEqual(pane.limitRecordings, looks)
    XCTAssertEqual(pane.limitHits.count, hits)
  }

  /// ⟲ The exit of the relaunched pane ends its adopted wait too (the App keeps the saved one: `LimitWatchWaits`).
  func testTheRelaunchedPanesExitEndsItsWait() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.exits()
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertNil(pane.banner)
  }

  /// ⟲ A wait on another account is not taken.
  func testAWaitOnAnotherAccountIsNotTaken() throws {
    let codex = codexLimited()
    let carried = try XCTUnwrap(codex.watch.carriedWait)
    let claude = Harness(.claudePersonal)
    claude.relaunch(carrying: carried, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertFalse(claude.watch.isWaiting)
    XCTAssertNil(claude.banner)
  }

  // MARK: Claude

  /// ⟲ A relaunched Claude pane shows today's words, then the stale path five minutes after the reset; nothing is ever typed (A1).
  func testAClaudeRelaunchShowsTheStalePathAndTypesNothing() throws {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(60))
    pane.send(.sessionStarted(.resume))
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    pane.tick(at: Harness.resetAt.addingTimeInterval(300))
    XCTAssertEqual(pane.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
    XCTAssertEqual(pane.banner?.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
    XCTAssertEqual(pane.typedContinues, 0)
  }

  func testExpiryPreservesTheShowPaneWarningUntilTheOwnerDismissesIt() throws {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(60))
    pane.send(.sessionStarted(.resume))
    let expiry = Harness.resetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    pane.tick(at: expiry.addingTimeInterval(-1))
    let warning = try XCTUnwrap(pane.banner)
    XCTAssertEqual(warning.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
    pane.tick(at: expiry)
    XCTAssertEqual(pane.banner, warning)
    pane.click(.showPane)
    XCTAssertEqual(pane.focuses, 1)
    pane.dismiss()
    pane.tick(at: expiry.addingTimeInterval(1))
    XCTAssertNil(pane.banner)
    XCTAssertTrue(pane.watch.isWaiting)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertTrue(pane.handOffs.isEmpty)
  }

  func testExpiryPreservesTurnOnUsageUntilTheChoiceGoesAway() throws {
    let pane = codexLimited { $0.policy = .ask }
    let expiry = Harness.weeklyResetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry)
    let offer = try XCTUnwrap(pane.banner)
    XCTAssertTrue(offer.buttons.contains { $0.action == .turnOnUsage })
    pane.isUsageOn = true
    pane.tick(at: expiry.addingTimeInterval(1))
    XCTAssertNil(pane.banner)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  func testExpiryPreservesAnUndismissedContinueByHandWarning() throws {
    let pane = codexLimited { $0.continueHold = .pane(why: "You typed in this session.") }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait))
    let expiry = Harness.weeklyResetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    try relaunched(pane, at: expiry.addingTimeInterval(-1))
    let warning = try XCTUnwrap(pane.banner)
    XCTAssertTrue(warning.text.contains("Continue by hand."))
    pane.tick(at: expiry)
    XCTAssertEqual(pane.banner, warning)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ Claude's own resume in the relaunched pane ends the adopted wait.
  func testClaudesOwnResumeEndsTheAdoptedWait() throws {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(60))
    pane.advance(to: Harness.resetAt)
    pane.notice(.fired)
    XCTAssertFalse(pane.watch.isWaiting)
  }

  // MARK: The owner's input at the limit (review HIGH-1)

  /// ⟲ A key at the limit in the old pane leaves the relaunched wait to the owner: today's give-up words, nothing typed at the reset.
  func testAnOwnersKeyAtTheLimitLeavesTheRelaunchedWaitToTheOwner() throws {
    let pane = codexLimited()
    pane.advance(by: 10)
    pane.ownerTypes()
    XCTAssertNotNil(pane.watch.carriedWait?.ownerInputAt)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertEqual(
      pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM. Corc stopped waiting to type “continue”. Continue by hand.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ A key in the relaunched pane is carried again: a second relaunch leaves the wait to the owner too.
  func testAKeyInTheRelaunchedPaneIsCarriedAgain() throws {
    let pane = codexLimited()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.advance(by: 10)
    pane.ownerTypes()
    XCTAssertNotNil(pane.watch.carriedWait?.ownerInputAt)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(1_200))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ With no key at the limit nothing is carried, and the relaunched pane types once (the control of the two above).
  func testWithNoKeyAtTheLimitNothingIsCarried() throws {
    let pane = codexLimited()
    XCTAssertNil(pane.watch.carriedWait?.ownerInputAt)
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// ⟲ Claude is never typed into: a key at its limit changes none of its words after a relaunch.
  func testAKeyAtAClaudeLimitChangesNoWords() throws {
    let pane = Harness()
    pane.ranOneTurn()
    pane.hitsTheLimit()
    pane.advance(by: 10)
    pane.ownerTypes()
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(60))
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
  }

  /// A draft left in the original pane before the limit arrived still belongs to the owner after relaunch.
  func testADraftBeforeTheHitHoldsTheRelaunchedContinue() throws {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.send(.promptSubmitted(promptID: "p2", markers: []))
    let keyAt = Harness.hitAt.addingTimeInterval(-5)
    pane.advance(to: keyAt)
    pane.ownerTypes()
    pane.advance(to: Harness.hitAt)
    pane.failsOnTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.machine.lastUserInputAt, keyAt)
    XCTAssertTrue(pane.machine.hasUnsentDraft)
    let wait = try XCTUnwrap(pane.watch.carriedWait)
    XCTAssertLessThan(keyAt, wait.hit.observedAt)
    XCTAssertNotNil(wait.ownerInputAt, "the original pane must carry the draft into its replacement")
    try relaunched(pane, at: Harness.hitAt.addingTimeInterval(600))
    XCTAssertTrue(pane.watch.isAdopted)
    XCTAssertFalse(pane.machine.hasUnsentDraft)
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 0, "a fresh pane must leave the unsent draft to the owner")
  }
}
