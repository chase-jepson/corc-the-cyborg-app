import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// Core-three F4 #3 — a Codex pane at its usage limit (§6, §3.10, I14). A banner with the reset date;
/// a typed "continue" only with `codexWritesEnabled` (off until C0b) and only as S4's plan says: after
/// the reset, once per reset, never under Ask me.
final class LimitWatchCodexTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  private func cleanTurn(_ pane: Harness) {
    pane.advance(by: 60)
    pane.send(.promptSubmitted(promptID: "bounded-clean", markers: []))
    pane.send(.turnEnded(TurnEnd(promptID: "bounded-clean")))
    pane.advance(by: 60)
  }

  /// ⟲ Bounded history guard: reverting either role or physical eviction makes
  /// this grow past the recorder's 40-file limit. The newest visible episode
  /// still dedups a normal natural report after older episodes were evicted.
  func testLongLivedRecorderKeepsFailureEndAndPhysicalHistoriesBounded() {
    for failed in [true, false] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      for number in 0..<120 {
        pane.send(.turnStarted(turnID: "bounded-\(number)"))
        pane.advance(by: 1)
        let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
          resetsAt: nil, observedAt: pane.now)
        if failed {
          pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit),
            turnID: "bounded-\(number)")))
        } else {
          pane.send(.limitReported(hit))
          pane.send(.turnEnded(TurnEnd(turnID: "bounded-\(number)")))
        }
        XCTAssertEqual(pane.recordingRequests.count, number + 1, "episode \(number), failed=\(failed)")
        pane.completeRecording(pane.recordingRequests[number], savedName: "visible-\(number).txt", hasRows: true)
        let counts = pane.watch.recordingHistoryCounts
        XCTAssertLessThanOrEqual(counts.failure, CodexLimitRecorder.maxFiles)
        XCTAssertLessThanOrEqual(counts.end, CodexLimitRecorder.maxFiles)
        XCTAssertLessThanOrEqual(counts.physical, CodexLimitRecorder.maxFiles)
        XCTAssertEqual(counts.pending, 0)
        if number < 119 {
          cleanTurn(pane)
          pane.advance(by: LimitWatchPane.noResetLookSpan + 1)
        }
      }
      cleanTurn(pane)
      pane.send(.turnStarted(turnID: "recent-duplicate"))
      pane.advance(by: 1)
      let recent = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
        resetsAt: nil, observedAt: pane.now)
      if failed {
        pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(recent),
          turnID: "recent-duplicate")))
      } else {
        pane.send(.limitReported(recent))
        pane.send(.turnEnded(TurnEnd(turnID: "recent-duplicate")))
      }
      XCTAssertEqual(pane.recordingRequests.count, 120, "recent visible episode still dedups")
    }
  }

  /// ⟲ Reservation guard: reverting the pending cap starts a 41st look;
  /// reverting protected eviction displaces a request before its callback.
  /// A late duplicate callback cannot spend the replacement's episode.
  func testRecorderSuppressesWhenAllSlotsArePendingAndAcceptsOutOfOrderCompletion() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    func nextFailure(_ number: Int) {
      pane.send(.turnStarted(turnID: "pending-\(number)"))
      pane.advance(by: 1)
      let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
        resetsAt: nil, observedAt: pane.now)
      pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit),
        turnID: "pending-\(number)")))
    }
    for number in 0..<CodexLimitRecorder.maxFiles {
      nextFailure(number)
      cleanTurn(pane)
      pane.advance(by: LimitWatchPane.noResetLookSpan + 1)
    }
    let first = pane.recordingRequests[0]
    let last = pane.recordingRequests[CodexLimitRecorder.maxFiles - 1]
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, CodexLimitRecorder.maxFiles)
    nextFailure(40)
    XCTAssertEqual(pane.recordingRequests.count, 40, "every slot is protected by a callback")
    XCTAssertEqual(pane.watch.recordingHistoryCounts.physical, 40)
    pane.completeRecording(first, savedName: "first-lines.txt", hasRows: false)
    cleanTurn(pane)
    pane.advance(by: LimitWatchPane.noResetLookSpan + 1)
    nextFailure(41)
    XCTAssertEqual(pane.recordingRequests.count, 41, "a completed oldest slot makes room")
    let newest = pane.recordingRequests[40]
    XCTAssertEqual(pane.watch.recordingHistoryCounts.physical, 40)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.failure, 40)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 40)
    pane.completeRecording(last, savedName: "last-visible.txt", hasRows: true)
    pane.completeRecording(first, savedName: "late-first.txt", hasRows: true)
    XCTAssertFalse(pane.selectRecording(first, hasRows: true), "evicted request cannot select rows")
    pane.completeRecording(newest, savedName: "newest-visible.txt", hasRows: true)
    cleanTurn(pane)
    nextFailure(42)
    XCTAssertEqual(pane.recordingRequests.count, 41, "the newer physical episode still owns its visible screen")
    pane.replaceRecordingMonitor()
    XCTAssertEqual(pane.watch.recordingHistoryCounts.physical, 0)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 0)
    cleanTurn(pane)
    nextFailure(43)
    XCTAssertEqual(pane.recordingRequests.count, 42, "replacement starts its own bounded history")
    pane.completeRecording(newest, savedName: "old-monitor-late.txt", hasRows: true)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 1, "old monitor callback cannot complete the new request")
  }

  /// ⟲ Protected-episode guard: reverting the in-flight exclusion in either
  /// history evicts the oldest request, and its delayed selection is refused.
  func testRecorderEvictsACompletedSlotBeforeAnOlderPendingRequest() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    for number in 0..<CodexLimitRecorder.maxFiles {
      pane.send(.turnStarted(turnID: "protected-\(number)"))
      pane.advance(by: 1)
      let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
        resetsAt: nil, observedAt: pane.now)
      pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit),
        turnID: "protected-\(number)")))
      cleanTurn(pane)
      pane.advance(by: LimitWatchPane.noResetLookSpan + 1)
    }
    let oldest = pane.recordingRequests[0]
    pane.completeRecording(pane.recordingRequests[39], savedName: "newer-visible.txt", hasRows: true)
    pane.send(.turnStarted(turnID: "protected-new"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
      resetsAt: nil, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit),
      turnID: "protected-new")))
    XCTAssertEqual(pane.recordingRequests.count, 41)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 40)
    XCTAssertTrue(pane.watch.recordingReservationsAreLinked, "every pending role and physical episode survives eviction")
    XCTAssertTrue(pane.selectRecording(oldest, hasRows: true), "oldest pending request keeps its physical reservation")
    pane.completeRecording(oldest, savedName: "oldest-visible.txt", hasRows: true)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.physical, 40)
  }

  /// ⟲ Pending-count guard: many natural turns can share one physical episode
  /// while each first look is provisional. Its reservations still have a cap.
  func testRecorderBoundsPendingRequestsWithinOnePhysicalEpisode() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    func nextFailure(_ number: Int) {
      pane.send(.turnStarted(turnID: "same-window-\(number)"))
      pane.advance(by: 1)
      let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
        resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
      pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit),
        turnID: "same-window-\(number)")))
    }
    for number in 0..<CodexLimitRecorder.maxFiles {
      nextFailure(number)
      XCTAssertEqual(pane.recordingRequests.count, number + 1)
      pane.noteFirstLook(pane.recordingRequests[number], hasRows: false)
      cleanTurn(pane)
    }
    XCTAssertEqual(pane.watch.recordingHistoryCounts.failure, 1)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.physical, 1)
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 40)
    nextFailure(40)
    XCTAssertEqual(pane.recordingRequests.count, 40, "one episode cannot accumulate unbounded callbacks")
    cleanTurn(pane)
    pane.send(.turnStarted(turnID: "uncategorized-full"))
    pane.send(.turnFailed(TurnFailure(error: "rate_limit_exceeded", kind: .other)))
    XCTAssertEqual(pane.recordingRequests.count, 40, "an uncategorized failure also needs a free reservation")
    pane.completeRecording(pane.recordingRequests[0], savedName: nil, hasRows: false)
    cleanTurn(pane)
    nextFailure(41)
    XCTAssertEqual(pane.recordingRequests.count, 41, "a freed reservation allows the next natural look")
    XCTAssertEqual(pane.watch.recordingHistoryCounts.pending, 40)
  }

  /// A replaced monitor's poll still drives the installed limit decisions and can
  /// make a handoff eligible. Only its passive recorder history is excluded; a
  /// current monitor can still record, including while an older request is pending.
  func testReplacedMonitorPollKeepsLimitEffectsWithoutBorrowingRecorderHistory() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.policy = .keepWorking
    pane.target = Harness.claudeTarget
    pane.canHandOffAutomatically = true
    pane.advance(to: Harness.hitAt)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = AgentSignal(generation: 1, at: pane.now,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    pane.sendToThePaneOnly(failure.kind)
    let events: [PaneSignalEvent] = [.signal(failure)]
    let current = pane.watch.updating(with: events, facts: pane.facts,
      recordingFromCurrentMonitor: true, askingContinue: { _ in (nil, .continueLine) })
    let stale = pane.watch.updating(with: events, facts: pane.facts,
      recordingFromCurrentMonitor: false, askingContinue: { _ in (nil, .continueLine) })

    let request = try XCTUnwrap(current.effects.recordLimitScreen, "current monitor still records")
    XCTAssertNil(stale.effects.recordLimitScreen, "old poll cannot reserve a replacement recorder request")
    var ordinary = current.effects
    ordinary.recordLimitScreen = nil
    XCTAssertEqual(stale.effects, ordinary, "banner, notice, hit, handoff and Continue eligibility stay delivered")
    XCTAssertNotNil(stale.effects.newLimitHit)
    XCTAssertEqual(stale.effects.handOff, Harness.claudeTarget)
    XCTAssertEqual(stale.watch.resettingRecordingForNewMonitor(), current.watch.resettingRecordingForNewMonitor())

    let laterStale = current.watch.updating(with: events, facts: pane.facts,
      recordingFromCurrentMonitor: false, askingContinue: { _ in (nil, .continueLine) })
    XCTAssertNil(laterStale.effects.recordLimitScreen)
    XCTAssertTrue(laterStale.watch.notingRecordingSelection(request, hasRows: true).maySaveRows,
      "an old poll cannot spend or replace a current monitor's pending visible save")

    let resumePane = Harness(.codexPersonal)
    resumePane.ranOneTurn()
    resumePane.codexWritesEnabled = true
    resumePane.advance(to: Harness.hitAt)
    let resumeHit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: resumePane.now)
    let resumeFailure = AgentSignal(generation: 1, at: resumePane.now,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(resumeHit))))
    resumePane.sendToThePaneOnly(resumeFailure.kind)
    let waiting = resumePane.watch.updating(with: [.signal(resumeFailure)], facts: resumePane.facts,
      recordingFromCurrentMonitor: false, askingContinue: { _ in (nil, .continueLine) })
    resumePane.advance(to: Harness.weeklyResetAt.addingTimeInterval(60))
    let due = waiting.watch.updating(with: [.signal(resumeFailure)], facts: resumePane.facts,
      recordingFromCurrentMonitor: false, askingContinue: { _ in (nil, .continueLine) })
    XCTAssertTrue(due.effects.typeContinue, "a stale poll still leaves an otherwise due Continue eligible")
  }

  private func limited(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(.codexPersonal)
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    return pane
  }

  /// ⟲ §6: "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM." — a reset days away shows its date.
  func testACodexLimitShowsTheResetDate() {
    let pane = limited()
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    XCTAssertEqual(pane.banner?.buttons, [AutomationBannerButton("Turn On Usage", action: .turnOnUsage)])
  }

  /// Ask me: Hand Off to Claude Now · Do Nothing (§6's Codex row).
  func testAskMeOffersHandOffAndDoNothing() {
    let pane = limited {
      $0.policy = .ask
      $0.isUsageOn = true
      $0.target = Harness.claudeTarget
    }
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    XCTAssertEqual(
      pane.banner?.buttons,
      [AutomationBannerButton("Hand Off to Claude Now", action: .handOffNow), AutomationBannerButton("Do Nothing", action: .dismiss)])
  }

  /// ⟲ I14: with `codexWritesEnabled`, one "continue" — not before the reset plus its jitter, then once,
  /// and never again for that reset.
  func testCodexGetsOneContinueAfterTheResetWithTheFlag() {
    let pane = limited { $0.codexWritesEnabled = true }
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(59))
    XCTAssertEqual(pane.typedContinues, 0, "never before the reset plus its jitter")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Typing “continue”…")
    pane.ticks(for: 60 * 60)
    XCTAssertEqual(pane.typedContinues, 1, "at most once per reset")
  }

  /// ⟲ I14: without the flag (the default until C0b) nothing is ever typed; the banner says when it
  /// resets and leaves the resume to the owner.
  func testCodexIsNeverTypedIntoWithoutTheFlag() {
    let pane = limited()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
  }

  /// ⟲ §6: CommandOS never types into a Codex pane under Ask me, also after C0b — and a switch to Ask me
  /// during the wait stops a typed "continue" that was due.
  func testCodexIsNeverTypedIntoUnderAskMe() {
    let asked = limited {
      $0.policy = .ask
      $0.codexWritesEnabled = true
    }
    asked.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    XCTAssertEqual(asked.typedContinues, 0)

    let switched = limited { $0.codexWritesEnabled = true }
    switched.policy = .ask
    switched.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    XCTAssertEqual(switched.typedContinues, 0)
  }

  /// A typed "continue" the injector refused says so on the banner, and is not typed again.
  func testARefusedContinueSaysWhyAndIsNotRetried() {
    let pane = limited { $0.codexWritesEnabled = true }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    let refused = pane.watch.notingContinueOutcome(
      failure: "Usage limit: Codex hit its weekly limit. Corc types nothing here.", at: pane.now)
    var facts = pane.facts
    facts = LimitWatchFacts(
      state: facts.state, paneName: facts.paneName, accounts: facts.accounts, quota: nil, isUsageOn: false,
      policy: .waitAndResume, capabilities: facts.capabilities, target: facts.target, canHandOffAutomatically: false,
      clock: ResumeClock(wall: Harness.weeklyResetAt.addingTimeInterval(120), awake: 120), jitterUnit: 0,
      timeText: Harness.text)
    let step = refused.updating(with: [], facts: facts)
    XCTAssertEqual(
      step.effects.shownBanner?.text,
      "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. "
        + "Corc did not type “continue”. Usage limit: Codex hit its weekly limit. Corc types nothing here. Continue in the pane.")
    XCTAssertFalse(step.effects.typeContinue)
  }

  // MARK: Usage fills the hit (when on)

  /// ⟲ A Codex limit record with no reset time: usage (when on) knows the weekly window is full until
  /// Monday; with usage off the reset stays unknown.
  func testUsageFillsTheResetOnlyWhenOn() {
    let facts = QuotaFacts(
      subscription: .codexPersonal, fiveHourFraction: 0, weeklyFraction: 1,
      resets: QuotaResets(weeklyReset: Harness.weeklyResetAt), freshness: .exact, observedAt: Harness.hitAt)
    let quota = LaunchQuota(facts: facts, hasFiveHourWindow: false, hasWeeklyWindow: true)
    let on = Harness(.codexPersonal)
    on.isUsageOn = true
    on.quota = quota
    on.ranOneTurn()
    on.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(on.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")

    let off = Harness(.codexPersonal)
    off.quota = quota
    off.ranOneTurn()
    off.hitsTheLimit(window: .unknown, resetsAt: nil)
    XCTAssertEqual(off.banner?.text, "Codex usage limit reached. Resets: unknown.")
  }

  /// A Codex limit notification names the account and the reset date.
  func testACodexLimitNotifies() {
    let pane = limited()
    XCTAssertEqual(pane.notices.map(\.title), ["Codex Personal: weekly limit reached"])
    XCTAssertEqual(pane.notices.map(\.body), ["codex·personal·opus 2 stopped at 3:05 PM. Resets Mon Oct 12, 9:00 AM."])
  }

  // MARK: Probe P1 — a limit in a turn's own token count (lane-cx6)

  /// A Codex pane whose turn `t2` reports the weekly limit in its token count, as Codex does mid-turn.
  private func limitedMidTurn(startSeen: Bool = true) -> Harness {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    if startSeen { pane.send(.turnStarted(turnID: "t2")) }
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.limitReported(hit))
    pane.advance(by: 1)
    return pane
  }

  private static let weeklyBanner = "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM."

  /// ⟲ The turn that reported the limit runs on to its own clean end — no resume: the pane stays limit-
  /// blocked, so the banner stays (it went with that end). A turn started after it is the owner's resume.
  func testTheLimitTurnsOwnEndIsNoResume() {
    let pane = limitedMidTurn()
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    pane.tick(at: Harness.hitAt.addingTimeInterval(60))
    guard case .limitBlocked = pane.machine.state else { return XCTFail("\(pane.machine.state)") }
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner)
    pane.send(.turnStarted(turnID: "t3"))
    XCTAssertNil(pane.banner, "the owner's turn after the limit resumes")
    XCTAssertEqual(pane.notices.filter { $0.kind == .continued }, [])
  }

  /// ⟲ review-cxr NIT: a turn nested in the limit's own turn, started and ended while that turn runs, is no
  /// resume either; nor is the limit turn's end after it.
  func testATurnNestedInTheLimitTurnIsNoResume() {
    let pane = limitedMidTurn()
    pane.send(.turnStarted(turnID: "child"))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner, "a nested start")
    pane.send(.turnEnded(TurnEnd(turnID: "child")))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner, "a nested end")
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner, "the limit turn's own end")
    pane.send(.turnStarted(turnID: "t3"))
    XCTAssertNil(pane.banner)
  }

  /// ⟲ (R2) The limit turn's start was never read: the first turn end after the limit is that turn's own.
  func testALimitTurnOfUnknownStartEndsNoWait() {
    let pane = limitedMidTurn(startSeen: false)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner)
    pane.send(.turnStarted(turnID: "t3"))
    XCTAssertNil(pane.banner)
  }

  /// ⟲ (review-cx6 LOW) A limit the watch learns of from the pane's state alone, while the pane's own turn
  /// still runs and the watch never saw it start: that turn's own end is no resume either. The pane's
  /// state machine says a turn runs (`turnSettle`).
  func testALimitLearnedFromTheStateWhileItsTurnRunsEndsNoWaitAtThatTurnsEnd() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.sendToThePaneOnly(.turnStarted(turnID: "t2"))
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.sendToThePaneOnly(.limitReported(hit))
    pane.tick(at: Harness.hitAt.addingTimeInterval(1))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner, "the wait starts from the pane's state")
    pane.advance(by: 1)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.banner?.text, Self.weeklyBanner, "the limit turn's own end")
    pane.send(.turnStarted(turnID: "t3"))
    XCTAssertNil(pane.banner)
  }
}

/// CX5: the limit continue's own switch (A2, D1), its wait for a pane that can take it, and the recorder's trigger (D5).
final class LimitWatchCodexSwitchTests: XCTestCase {
  private typealias Harness = LimitWatchHarness

  /// Two genuine failed turns share a rounded timestamp. The second remains a
  /// recorder opportunity, but the installed at-or-before resume rule prevents
  /// a new wait, handoff, rotation offer, or typed Continue for it.
  func testTiedSecondFailureIsPassiveOnly() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.codexWritesEnabled = true
    pane.codexLimitContinue = true
    pane.policy = .keepWorking
    pane.target = Harness.claudeTarget
    pane.canHandOffAutomatically = true
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "first"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))
    pane.send(.turnFailed(failure))
    XCTAssertTrue(pane.watch.isWaiting)
    XCTAssertEqual(pane.limitRecordings, 1)
    XCTAssertEqual(pane.limitHits.count, 1)
    pane.noteFirstLook(try XCTUnwrap(pane.recordingRequests.first), hasRows: false)

    pane.send(.turnStarted(turnID: "second"))
    XCTAssertFalse(pane.watch.isWaiting)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "second")))
    XCTAssertEqual(pane.limitRecordings, 2, "the distinct failed turn can be sampled")
    XCTAssertFalse(pane.watch.isWaiting, "a tied report cannot reopen the active wait")
    XCTAssertEqual(pane.limitHits.count, 1, "no second hit or rotation offer")
    XCTAssertEqual(pane.handOffs.count, 1, "no second automatic handoff")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 0, "no wait means no due Continue")
    XCTAssertFalse(pane.watch.isWaiting)
  }

  private func savedFailure(in pane: Harness) throws -> (kind: AgentSignal.Kind, at: Date) {
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "A"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = AgentSignal.Kind.turnFailed(
      TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "A"))
    pane.send(failure)
    let request = try XCTUnwrap(pane.recordingRequests.first)
    pane.completeRecording(request, savedName: "A-lines.txt", hasRows: false)
    return (failure, pane.now)
  }

  func testOldSavedFailureCannotGiveADifferentWaitItsReset() throws {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.codexLimitContinue = true
    let first = try savedFailure(in: pane)
    pane.advance(by: 60)
    pane.send(.turnStarted(turnID: "B"))
    pane.send(.turnEnded(TurnEnd(turnID: "B")))
    pane.advance(by: 60)
    pane.send(.turnStarted(turnID: "C"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "C")))
    XCTAssertTrue(pane.watch.isWaiting)
    XCTAssertNil(pane.watch.hit?.resetsAt)
    pane.send(first.kind, at: first.at)
    XCTAssertNil(pane.watch.hit?.resetsAt, "the completed turn cannot schedule this pane's next Continue")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 0)
  }

  func testSavedDuplicateAfterNewStartPreservesTheSameStampRecording() throws {
    let pane = Harness(.codexPersonal)
    let first = try savedFailure(in: pane)
    pane.advance(by: 60)
    pane.send(.turnStarted(turnID: "B"))
    let before = pane.limitRecordings
    pane.send(first.kind, at: first.at)
    XCTAssertEqual(pane.limitRecordings, before)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "B")))
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertEqual(pane.limitRecordings, before + 1)
    let request = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(request.needsVisibleFirstLook)
    XCTAssertTrue(pane.selectRecording(request, hasRows: true))
  }

  func testPendingDuplicateDoesNotTakeNewTurnsSameStampRecording() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "A"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let a = AgentSignal.Kind.turnFailed(
      TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "A"))
    pane.send(a)
    let first = try XCTUnwrap(pane.recordingRequests.first)
    pane.noteFirstLook(first, hasRows: false)

    pane.send(.turnStarted(turnID: "B"))
    XCTAssertFalse(pane.watch.isWaiting)
    pane.send(a, at: pane.now)
    XCTAssertEqual(pane.limitRecordings, 1, "A's pending save must not take B's opportunity")
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "B")))
    XCTAssertEqual(pane.limitRecordings, 2)
    XCTAssertFalse(pane.watch.isWaiting)
    let second = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(second.needsVisibleFirstLook)
    XCTAssertTrue(second.preserveMetadata)
    XCTAssertTrue(pane.selectRecording(second, hasRows: true), "B may select its own rows")
  }

  func testMissingEndIDDuplicateCannotTakeNewTurnsSameStampRecording() throws {
    let row = Data(#"{"timestamp":"2026-10-08T21:05:01Z","type":"event_msg","payload":{"type":"task_complete","error":{"codex_error_info":"usage_limit_exceeded"}}}"#.utf8)
    guard let parsedSignal = CodexRolloutRecordParser.parse(line: row)
      .signal(generation: 1, subscription: .codexPersonal, receivedAt: Harness.hitAt),
      case .turnFailed(let parsed) = parsedSignal.kind
    else { return XCTFail("the parser must accept a missing task_complete.turn_id") }
    XCTAssertNil(parsed.turnID)
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "A"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let a = AgentSignal.Kind.turnFailed(
      TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit)))
    pane.send(a)
    let first = try XCTUnwrap(pane.recordingRequests.first)
    pane.completeRecording(first, savedName: "A-lines.txt", hasRows: false)

    pane.send(.turnStarted(turnID: "B"))
    XCTAssertFalse(pane.watch.isWaiting)
    pane.send(a, at: pane.now)
    XCTAssertEqual(pane.limitRecordings, 1, "an unlabelled A record cannot claim B's rows")
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "B")))
    XCTAssertEqual(pane.limitRecordings, 2)
    XCTAssertFalse(pane.watch.isWaiting)
    let second = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(second.needsVisibleFirstLook)
    XCTAssertTrue(pane.selectRecording(second, hasRows: true), "B keeps the visible opportunity")
    let aRows = PaneScreen(rows: ["A's old limit"], cursorRow: 0,
      cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let bRows = PaneScreen(rows: ["B's own limit"], cursorRow: 0,
      cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let plan = LimitScreenCapturePlan.begin(request: second, at: pane.now) { aRows }
    let capture = try XCTUnwrap(plan.captureLater(at: pane.now.addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: true, screen: { bRows },
      cliVersion: nil, rolloutPath: nil))
    XCTAssertNil(capture.looks.first?.screen, "A's old rows cannot be attributed to B")
    XCTAssertEqual(capture.looks.last?.screen?.rows, ["B's own limit"])

    pane.advance(by: 60)
    pane.send(.turnStarted(turnID: "C"))
    pane.advance(by: 1)
    let other = UsageLimitHit(subscription: .codexPersonal, window: .unknown,
      resetsAt: nil, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(other), turnID: "C")))
    XCTAssertTrue(pane.watch.isWaiting)
    XCTAssertNil(pane.watch.hit?.resetsAt)
    pane.send(a, at: hit.observedAt)
    XCTAssertNil(pane.watch.hit?.resetsAt, "A's old reset cannot fill C's wait")
  }

  func testAmbiguousMissingEndIDAtNewStartDoesNotClaimItsRowsOrControl() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "A"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let noID = AgentSignal.Kind.turnFailed(
      TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit)))
    pane.send(noID)
    pane.noteFirstLook(try XCTUnwrap(pane.recordingRequests.first), hasRows: false)
    pane.send(.turnStarted(turnID: "B"))
    pane.send(noID, at: pane.now)
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertEqual(pane.limitRecordings, 1, "the unlabelled row could still be A's")
    XCTAssertEqual(pane.limitHits.count, 1)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "B")))
    XCTAssertEqual(pane.limitRecordings, 2, "a later native B id proves its own passive opportunity")
    XCTAssertFalse(pane.watch.isWaiting)
  }

  func testMissingEndIDWithLaterStampCanRecordTheNewTurnPassively() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "A"))
    let aHit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(aHit))))
    pane.completeRecording(try XCTUnwrap(pane.recordingRequests.first), savedName: "A-lines.txt", hasRows: false)

    pane.advance(by: 1)
    pane.send(.turnStarted(turnID: "B"))
    let bHit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(bHit))))
    XCTAssertEqual(pane.limitRecordings, 2, "the later stamp and observed B start distinguish this failure")
    XCTAssertFalse(pane.watch.isWaiting)
    XCTAssertTrue(try XCTUnwrap(pane.recordingRequests.last).needsVisibleFirstLook)
  }

  func testTiedFailureDetailsAndDuplicatesAreNotAnotherPassiveTurn() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))
    pane.send(.turnFailed(failure))
    pane.noteFirstLook(try XCTUnwrap(pane.recordingRequests.first), hasRows: false)
    pane.send(.turnStarted(turnID: "next"))
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "next")))
    XCTAssertEqual(pane.limitRecordings, 2)
    pane.send(.limitReported(hit))
    pane.send(.turnFailed(failure))
    XCTAssertEqual(pane.limitRecordings, 2, "a detail or duplicate report is not a third turn")
    XCTAssertFalse(pane.watch.isWaiting)
  }

  private func limited(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    let pane = Harness(.codexPersonal)
    configure(pane)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    return pane
  }

  // MARK: The switch (A2, D1)

  /// ⟲ A13, mutant: writes on and the switch off give the owner's banner, and nothing is ever typed.
  func testWritesOnAndTheSwitchOffLeaveTheResumeToTheOwner() {
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.codexLimitContinue = false
    }
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
  }

  /// ⟲ The switch going off during the wait stops a "continue" that was due.
  func testTheSwitchGoingOffMidWaitStopsTheContinue() {
    let pane = limited { $0.codexWritesEnabled = true }
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.codexLimitContinue = false
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ The effect names the due time the verdict checks again: the reset plus this wait's jitter.
  func testTheContinuesEffectNamesItsDueTime() {
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.jitterUnit = 0.5
    }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(89))
    XCTAssertEqual(pane.typedContinues, 0)
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(90))
    XCTAssertEqual(pane.continueDues, [Harness.weeklyResetAt.addingTimeInterval(90)])
  }

  // MARK: The pane can't take it now

  /// ⟲ Due, and the pane can't take it: nothing typed, the banner says why, and once it can, the one "continue" goes.
  func testADueContinueWaitsForThePaneAndThenGoes() {
    let hold = "A permission prompt shows in this session."
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.continueHold = .pane(why: hold)
    }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(61))
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(
      pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc types “continue” once this session can take it: \(hold)")
    pane.continueHold = nil
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(120))
    XCTAssertEqual(pane.typedContinues, 1)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Typing “continue”…")
  }

  /// The notes that ask the owner to act, as the banner's kind carries them.
  private func askNotes(_ pane: Harness) -> [LimitBannerNote]? {
    guard case .limit(_, _, _, _, let notes)? = pane.banner?.detail.kind else { return nil }
    return notes
  }

  /// ⟲ I1: it waits a bounded time, then the owner resumes, for good, and is told so: a note and an ask. A later moment when the pane could take it types nothing.
  func testAPaneThatNeverTakesItTellsTheOwnerAndStopsForGood() {
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.continueHold = .pane(why: "You typed in this session.")
    }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait - 1))
    XCTAssertEqual(askNotes(pane), [], "while it waits nothing asks")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait))
    let gaveUp = "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc stopped waiting to type “continue”. Continue by hand."
    XCTAssertEqual(pane.banner?.text, gaveUp)
    XCTAssertEqual(askNotes(pane), [.continueGaveUp(.continueLine)])
    pane.continueHold = nil
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, gaveUp, "the note stays while the wait does")
    XCTAssertEqual(askNotes(pane), [.continueGaveUp(.continueLine)])
  }

  /// ⟲ The wait's own note goes with the wait: the switch going off mid-wait leaves no "once this session can take it" behind.
  func testTheWaitsNoteGoesWhenTheWaitDoes() {
    for hold in [LimitContinueHold.pane(why: "A key went in."), .screenNotCaptured] {
      let pane = limited {
        $0.codexWritesEnabled = true
        $0.continueHold = hold
      }
      pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(61))
      XCTAssertNotEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.", "\(hold) has its note")
      pane.codexLimitContinue = false
      pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(62))
      XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.", "\(hold)")
      XCTAssertEqual(askNotes(pane), [], "\(hold)")
    }
  }

  /// ⟲ I3, N8: a screen Corc can't recognize has its own plain words and no ask yet, never "Corc types “continue” once this session can take it: Corc types nothing here". The wait stands: if a
  /// later look does recognize it, the one "continue" goes.
  func testAnUncapturedScreenSaysSoInItsOwnWords() {
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.continueHold = .screenNotCaptured
    }
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(61))
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(
      pane.banner?.text,
      "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc can't recognize this session's screen yet, so it isn't typing. It keeps checking.")
    XCTAssertEqual(askNotes(pane), [], "N8: no ask until the give-up")
    XCTAssertFalse(LimitBannerNote.screenNotCaptured.isAsk)
    pane.continueHold = nil
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(120))
    XCTAssertEqual(pane.typedContinues, 1)
  }

  /// ⟲ N8 (19 new asks in 100 s, review-cx5): a screen Corc can't recognize, alternating with a pane hold, never asks, however often it flips. The give-up asks,
  /// once, and says "by hand": from there Corc types nothing more.
  func testAFlappingScreenAsksOnlyAtTheGiveUp() {
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.continueHold = .screenNotCaptured
    }
    var at = Harness.weeklyResetAt.addingTimeInterval(61)
    for flip in 0..<20 {
      pane.continueHold = flip.isMultiple(of: 2) ? .screenNotCaptured : .pane(why: "A key went in.")
      pane.tick(at: at)
      at = at.addingTimeInterval(5)
      XCTAssertFalse(askNotes(pane)?.contains { $0.isAsk } ?? true, "flip \(flip)")
      XCTAssertEqual(pane.typedContinues, 0)
    }
    pane.continueHold = .screenNotCaptured
    pane.tick(at: at.addingTimeInterval(LimitDefaults.continuePaneWait))
    XCTAssertEqual(askNotes(pane), [.continueGaveUp(.continueLine)])
    XCTAssertTrue(LimitBannerNote.continueGaveUp(.continueLine).isAsk)
    XCTAssertTrue(pane.banner?.text.hasSuffix("Corc stopped waiting to type “continue”. Continue by hand.") ?? false, pane.banner?.text ?? "")
    pane.continueHold = nil
    pane.tick(at: at.addingTimeInterval(LimitDefaults.continuePaneWait + 60))
    XCTAssertEqual(pane.typedContinues, 0, "it said by hand, and it stays so")
  }

  /// ⟲ N10: a goal the owner paused gets their choice in the banner's words, no ask during the wait and none at the give-up, and nothing is typed.
  func testAGoalTheOwnerPausedIsNeverAsked() {
    XCTAssertEqual(LimitContinueHold(holds: [.limitGoalPausedByOwner]), .goalPausedByOwner)
    XCTAssertEqual(LimitContinueHold(holds: [.limitGoalPausedByOwner, .permissionPrompt]), .pane(why: InjectionHold.permissionPrompt.text))
    let pane = limited {
      $0.codexWritesEnabled = true
      $0.continueHold = .goalPausedByOwner
    }
    let start = Harness.weeklyResetAt.addingTimeInterval(61)
    pane.tick(at: start)
    XCTAssertEqual(
      pane.banner?.text,
      "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. You paused this session's goal, so Corc types nothing here.")
    XCTAssertFalse(askNotes(pane)?.contains { $0.isAsk } ?? true)
    pane.tick(at: start.addingTimeInterval(LimitDefaults.continuePaneWait + 60))
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertFalse(askNotes(pane)?.contains { $0.isAsk } ?? true, "not at the give-up either")
  }

  /// ⟲ I3: the verdict's holds as the watch words them. A hold that says what's on screen, an overlay or a key, comes before "can't recognize it", so a passing overlay asks nothing.
  func testAVerdictsHoldsBecomeTheWatchsWords() {
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: Harness.hitAt)
    XCTAssertNil(LimitContinueHold(holds: []))
    XCTAssertEqual(LimitContinueHold(holds: [.limitScreenNotCaptured]), .screenNotCaptured)
    XCTAssertEqual(LimitContinueHold(holds: [.limitScreenNotCaptured, .permissionPrompt]), .pane(why: InjectionHold.permissionPrompt.text))
    XCTAssertEqual(LimitContinueHold(holds: [.limitBlocked(hit)]), .pane(why: InjectionHold.limitBlocked(hit).text))
    XCTAssertEqual(LimitContinueHold(holds: [.limitBoxHasText]), .pane(why: "This session's input box has text in it."))
  }

  // MARK: F2: only a reset the CLI reported types

  private func usage(_ freshness: QuotaFreshness) -> LaunchQuota {
    let facts = QuotaFacts(
      subscription: .codexPersonal, fiveHourFraction: 0, weeklyFraction: 1,
      resets: QuotaResets(weeklyReset: Harness.weeklyResetAt), freshness: freshness, observedAt: Harness.hitAt)
    return LaunchQuota(facts: facts, hasFiveHourWindow: false, hasWeeklyWindow: true)
  }

  /// ⟲ F2: a reset usage knows and the CLI didn't report: the banner may show its time, and says the owner resumes; nothing is ever typed, exact reading or not.
  func testAResetFromUsageNeverTypes() {
    for freshness in [QuotaFreshness.exact, .stale] {
      let pane = Harness(.codexPersonal)
      pane.codexWritesEnabled = true
      pane.isUsageOn = true
      pane.quota = usage(freshness)
      pane.ranOneTurn()
      pane.hitsTheLimit(window: .unknown, resetsAt: nil)
      XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.", "\(freshness)")
      pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(130))
      XCTAssertEqual(pane.typedContinues, 0, "\(freshness)")
      XCTAssertEqual(pane.continueDues, [], "\(freshness)")
      XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.", "\(freshness)")
    }
  }

  /// ⟲ F2: a reset the CLI named that was past at the hit is no reset it reported: usage's time doesn't make it one.
  func testAPastResetFromTheCLIFilledByUsageNeverTypes() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.quota = usage(.exact)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.hitAt.addingTimeInterval(-60))
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(130))
    XCTAssertEqual(pane.typedContinues, 0)
    // The pane's state knew of the block before the watch's first report (a pane adopted after it), so no fold of the state tidies that report's old reset away.
    let adopted = Harness(.codexPersonal)
    adopted.codexWritesEnabled = true
    adopted.isUsageOn = true
    adopted.quota = usage(.exact)
    adopted.ranOneTurn()
    adopted.advance(to: Harness.hitAt)
    adopted.sendToThePaneOnly(.turnStarted())
    let early = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: adopted.now)
    adopted.sendToThePaneOnly(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(early))))
    adopted.advance(by: 60)
    let late = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.hitAt.addingTimeInterval(-60), observedAt: adopted.now)
    adopted.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(late))))
    XCTAssertEqual(adopted.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    adopted.tick(at: Harness.weeklyResetAt.addingTimeInterval(130))
    XCTAssertEqual(adopted.typedContinues, 0)
  }

  /// ⟲ F2: once the CLI does report a reset, the wait is Corc's again: its words say so, and the one "continue" goes.
  func testAResetTheCLIReportsLaterTypes() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.isUsageOn = true
    pane.quota = usage(.exact)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    pane.advance(by: 1)
    let named = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(named))))
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.quota = nil
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(61))
    XCTAssertEqual(pane.typedContinues, 1)
  }

  // MARK: I5: a past reset doesn't read as upcoming

  /// ⟲ I5: with writes off, the owner's words say "Resets" until the time, and from it on don't read as still to come. The kind says it too, with the same reset.
  func testAPastResetDoesNotReadAsUpcoming() {
    let pane = limited()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(-1))
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt)
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
    guard case .limit(_, _, let next, _, _)? = pane.banner?.detail.kind else { return XCTFail("\(String(describing: pane.banner))") }
    XCTAssertEqual(next, .resetPassed)
    XCTAssertEqual(pane.banner?.detail.numbers.reset?.date, Harness.weeklyResetAt)
  }

  /// ⟲ I5: a reset within the hour reads as a time, as it did before it passed. And the same with writes on: "Resumes" doesn't read as upcoming either.
  func testAPastResetKeepsItsTimesForm() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.continueHold = .pane(why: "A key went in.")
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .fiveHour, resetsAt: Harness.resetAt)
    XCTAssertEqual(pane.banner?.text, "Codex 5-hour limit reached. Resumes at 3:10 PM.")
    pane.tick(at: Harness.resetAt)
    XCTAssertEqual(pane.banner?.text, "Codex 5-hour limit reached. It was due to reset at 3:10 PM.")
  }

  // MARK: A goal at its limit (Chase, 2026-11-02: "Yes, resume it")

  /// A Codex pane whose goal is at its limit: the screen asks for `/goal resume`, as the App's look says.
  private func goalAtItsLimit(_ configure: (Harness) -> Void = { _ in }) -> Harness {
    limited {
      $0.codexWritesEnabled = true
      $0.continueResume = .goalResume
      configure($0)
    }
  }

  /// ⟲ What the screen asks for is what the watch plans: `/goal resume` once due, in its words, and the plain line's words stay the plain line's. The rest is the same schedule: not a second early.
  func testAGoalsScreenPlansItsOwnResume() {
    let pane = goalAtItsLimit()
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. Resumes Mon Oct 12, 9:00 AM.")
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(59))
    XCTAssertEqual(pane.typedContinues, 0)
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedResumes, [.goalResume])
    XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Typing “/goal resume”…")
    let plain = limited { $0.codexWritesEnabled = true }
    plain.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(plain.typedResumes, [.continueLine])
    XCTAssertEqual(plain.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Typing “continue”…")
  }

  /// ⟲ The banner says what Corc will type, in each form: while the pane can't take it, when it couldn't, and when the wait ran out.
  func testTheBannerSaysWhatCorcWillType() {
    let waiting = goalAtItsLimit { $0.continueHold = .pane(why: "A key went in.") }
    waiting.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(
      waiting.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc types “/goal resume” once this session can take it: A key went in.")
    waiting.tick(at: Harness.weeklyResetAt.addingTimeInterval(60 + LimitDefaults.continuePaneWait))
    let gaveUp = "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc stopped waiting to type “/goal resume”. Type it by hand."
    XCTAssertEqual(waiting.banner?.text, gaveUp)
    XCTAssertEqual(askNotes(waiting), [.continueGaveUp(.goalResume)])
    waiting.continueHold = nil
    waiting.ticks(for: 3_600)
    XCTAssertEqual(waiting.typedContinues, 0, "it gave up for good")

    let refused = goalAtItsLimit()
    refused.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    refused.continueOutcome(failure: "the box changed")
    XCTAssertEqual(
      refused.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM. Corc did not type “/goal resume”. The box changed. Type “/goal resume” in the pane.")
    XCTAssertEqual(askNotes(refused), [.typedContinueFailed(.notWritten("the box changed"), resume: .goalResume)])
    XCTAssertEqual(refused.typedContinues, 1, "not typed again")
  }

  /// ⟲ The switch and the seal are the plain line's: with either off, the same banner as ever and nothing typed, whatever the screen asks for. Ask me too.
  func testAGoalResumeTakesTheSameSwitches() {
    for configure in [{ (pane: Harness) in pane.codexLimitContinue = false }, { $0.codexWritesEnabled = false }, { $0.policy = .ask }] as [(Harness) -> Void] {
      let pane = goalAtItsLimit(configure)
      pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(3_600))
      XCTAssertEqual(pane.typedContinues, 0)
      XCTAssertEqual(pane.banner?.text, "Codex weekly limit reached. It was due to reset Mon Oct 12, 9:00 AM.")
    }
    let noReset = Harness(.codexPersonal)
    noReset.codexWritesEnabled = true
    noReset.continueResume = .goalResume
    noReset.isUsageOn = true
    noReset.quota = usage(.exact)
    noReset.ranOneTurn()
    noReset.hitsTheLimit(window: .unknown, resetsAt: nil)
    noReset.tick(at: Harness.weeklyResetAt.addingTimeInterval(130))
    XCTAssertEqual(noReset.typedContinues, 0, "F2: a reset from usage never types, here either")
  }

  /// ⟲ After `/goal resume`, the goal's `task_started` ends the wait as any turn does: its banner goes, and no second write follows. Then the same reset coming back stays once per reset.
  func testAGoalResumeIsOncePerReset() {
    let pane = goalAtItsLimit()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    XCTAssertEqual(pane.typedContinues, 1)
    pane.continueOutcome(failure: nil)
    pane.send(.goalCommand)
    pane.advance(by: 0.01)
    pane.send(.turnStarted(turnID: "goal", isContinuation: true))
    XCTAssertFalse(pane.watch.isWaiting, "the goal's own turn: no wait stands")
    XCTAssertEqual(pane.banner?.text, "Codex continued at 9:01 AM.")
    pane.ticks(for: 600)
    XCTAssertEqual(pane.typedContinues, 1)
    // The same reset comes back: Codex names a time within the same window. The owner's banner, never a second write, for as long as it stands.
    pane.advance(by: 1)
    let same = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt.addingTimeInterval(20 * 60), observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(same))))
    XCTAssertTrue(pane.watch.isWaiting)
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 1, "once per reset")
    // And a reset that is already past when it fails: nothing the CLI reported to wait for.
    pane.send(.turnStarted(turnID: "goal2", isContinuation: true))
    pane.advance(by: 1)
    let past = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(past))))
    pane.ticks(for: 3_600)
    XCTAssertEqual(pane.typedContinues, 1, "a reset already past")
    XCTAssertEqual(pane.typedResumes, [.goalResume])
  }

  /// ⟲ That goal hits the limit again on a new window or reset: by the existing rule, a new wait, and its own `/goal resume` at its own time.
  func testAGoalsNewResetGetsItsOwnResume() {
    let pane = goalAtItsLimit()
    pane.tick(at: Harness.weeklyResetAt.addingTimeInterval(60))
    pane.continueOutcome(failure: nil)
    pane.send(.goalCommand)
    pane.send(.turnStarted(turnID: "goal", isContinuation: true))
    pane.advance(by: 1)
    let next = Harness.weeklyResetAt.addingTimeInterval(7 * 86_400)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: next, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.typedContinues, 1)
    pane.tick(at: next.addingTimeInterval(59))
    XCTAssertEqual(pane.typedContinues, 1, "not before its own reset plus its jitter")
    pane.tick(at: next.addingTimeInterval(60))
    XCTAssertEqual(pane.typedResumes, [.goalResume, .goalResume])
    // Another window with the same reset is another limit too.
    pane.continueOutcome(failure: nil)
    pane.send(.turnStarted(turnID: "goal2", isContinuation: true))
    pane.advance(by: 1)
    let other = UsageLimitHit(subscription: .codexPersonal, window: .fiveHour, resetsAt: next.addingTimeInterval(3_600), observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(other))))
    pane.tick(at: next.addingTimeInterval(3_660))
    XCTAssertEqual(pane.typedResumes, [.goalResume, .goalResume, .goalResume])
  }

  /// ⟲ I5: Claude's words stay: its own auto-continue's sentence, past the reset too. The window's own wait ends at its stale path, which has its own words.
  func testClaudesWordsDoNotChangePastTheReset() {
    let pane = Harness(.claudePersonal)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    pane.tick(at: Harness.resetAt.addingTimeInterval(1))
    XCTAssertEqual(pane.banner?.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
  }

  /// ⟲ No reset known: no "continue", ever, and the banner says it doesn't know (D3).
  func testNoResetMeansNoContinue() {
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .unknown, resetsAt: nil)
    pane.ticks(for: 30 * 24 * 3_600 / 100)
    XCTAssertEqual(pane.typedContinues, 0)
    XCTAssertEqual(pane.banner?.text, "Codex usage limit reached. Resets: unknown.")
  }

  // MARK: The recorder's trigger (D5)

  /// ⟲ A13, mutant: a Codex limit asks for the recorder with Codex typing off and the switch off, in an ordinary install.
  func testTheRecorderRunsWithCodexWritesOff() {
    let pane = limited {
      $0.codexWritesEnabled = false
      $0.codexLimitContinue = false
    }
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ Once per hit: ticks and later reports of the same limit ask for no more. A new limit after a clean end does.
  func testTheRecorderRunsOncePerHit() {
    let pane = limited()
    XCTAssertEqual(pane.recordedKinds, [.usageLimit], "a failed turn records at once")
    pane.ticks(for: 600)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))))
    XCTAssertEqual(pane.limitRecordings, 1)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt.addingTimeInterval(7 * 86_400))
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  /// A no-view attempt cannot consume this limit's only opportunity to capture rows.
  func testASecondNaturalHitMayRetryTheSameLimitAfterNoView() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1)
    let first = pane.recordingRequests[0]
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1, "duplicate reports while the recorder is in flight")
    pane.completeRecording(first, savedName: "lines-only.txt", hasRows: false)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
    let second = pane.recordingRequests[1]
    XCTAssertTrue(second.needsVisibleFirstLook)
    pane.completeRecording(second, savedName: "with-rows.txt", hasRows: true)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2, "a saved visible look spends the key")
  }

  func testRejectedSaveCanRetryOnlyOnANewNaturalLimit() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let first = pane.recordingRequests[0]
    pane.completeRecording(first, savedName: nil, hasRows: false)
    pane.ticks(for: 600)
    XCTAssertEqual(pane.limitRecordings, 1, "a failed disk write does not cause a hot loop")
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
    pane.completeRecording(first, savedName: "stale.txt", hasRows: true)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2, "the newer request remains in flight")
    pane.completeRecording(pane.recordingRequests[1], savedName: nil, hasRows: false)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt.addingTimeInterval(7 * 86_400))
    XCTAssertEqual(pane.limitRecordings, 3, "a genuinely new limit remains eligible")
  }

  func testAReportThatFillsInTheWindowAlsoFillsThePendingRecordingKey() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1, "the same failed turn's detail is not a second look")
    pane.completeRecording(pane.recordingRequests[0], savedName: "lines-only.txt", hasRows: false)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.recordingRequests.last?.needsVisibleFirstLook, true)
  }

  func testAReplacementMonitorCannotInheritTheOldRowlessFileOrCallback() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let old = pane.recordingRequests[0]
    pane.completeRecording(old, savedName: "old-lines.txt", hasRows: false)
    let banner = pane.banner
    pane.replaceRecordingMonitor()
    XCTAssertEqual(pane.banner, banner)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let current = pane.recordingRequests[1]
    XCTAssertFalse(current.needsVisibleFirstLook)
    pane.completeRecording(old, savedName: "late-old-rows.txt", hasRows: true)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2, "the current monitor's request remains in flight")
  }

  func testANaturalSameBlockReportCanRetryAfterTheRowlessSave() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    pane.completeRecording(pane.recordingRequests[0], savedName: "lines-only.txt", hasRows: false)
    let report = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.limitReported(report))
    XCTAssertEqual(pane.limitRecordings, 2)
    XCTAssertTrue(pane.recordingRequests[1].needsVisibleFirstLook)
    pane.completeRecording(pane.recordingRequests[1], savedName: "visible.txt", hasRows: true)
    pane.send(.limitReported(report))
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  func testOverlappingCleanEndAndFailureShareOneProvisionalReservation() {
    let (pane, hit) = reportingMidTurn()
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
    let end = pane.recordingRequests[0]
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.limitRecordings, 1, "the failure must not make another lines-only file")
    pane.completeRecording(end, savedName: "only-lines.txt", hasRows: false)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.limitRecordings, 2, "a later natural failure keeps its independent visible chance")
    XCTAssertTrue(pane.recordingRequests[1].needsVisibleFirstLook)
  }

  func testPendingCrossRoleDriftSharesOnePhysicalRowlessOpportunity() {
    let (pane, _) = reportingMidTurn()
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    let end = pane.recordingRequests[0]
    let reset = Harness.weeklyResetAt
    for minute in [31, 62] {
      pane.advance(by: 30)
      let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
        resetsAt: reset.addingTimeInterval(Double(minute * 60)), observedAt: pane.now)
      pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
      if minute == 31 {
        XCTAssertEqual(pane.recordingRequests.count, 1)
        pane.completeRecording(end, savedName: "end-lines.txt", hasRows: false)
      }
    }
    XCTAssertEqual(pane.recordingRequests.count, 2)
    XCTAssertTrue(pane.recordingRequests[1].needsVisibleFirstLook)
    pane.completeRecording(pane.recordingRequests[1], savedName: "failure-visible.txt", hasRows: true)
    pane.advance(by: 30)
    pane.send(.turnStarted(turnID: "later-end"))
    pane.advance(by: 1)
    pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: reset.addingTimeInterval(31 * 60), observedAt: pane.now)))
    pane.send(.turnEnded(TurnEnd(turnID: "later-end")))
    XCTAssertEqual(pane.recordingRequests.count, 2, "the physical episode already has its visible screen")
  }

  func testCaptureGatheringDoesNotReadLaterRowsAfterContextChanges() {
    let request = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: false)
    var reads = 0
    let initial = LimitScreenCapturePlan.begin(request: request, at: Harness.hitAt) { reads += 1; return nil }
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    let monitor = NSObject()
    let epoch = UUID()
    let original = LimitScreenCaptureContext(monitor: monitor, serviceEpoch: epoch,
      account: .codexPersonal, machine: pane.machine, state: pane.machine.state)
    pane.send(.turnStarted(turnID: "new-turn"))
    let changedTurn = LimitScreenCaptureContext(monitor: monitor, serviceEpoch: epoch,
      account: .codexPersonal, machine: pane.machine, state: pane.machine.state)
    XCTAssertNotEqual(original, changedTurn)
    XCTAssertNotEqual(original, LimitScreenCaptureContext(monitor: NSObject(), serviceEpoch: epoch,
      account: .codexPersonal, machine: original.machine, state: original.state))
    XCTAssertNotEqual(original, LimitScreenCaptureContext(monitor: monitor, serviceEpoch: UUID(),
      account: .codexPersonal, machine: original.machine, state: original.state))
    let changedThread = LimitScreenCaptureContext(monitor: monitor, serviceEpoch: epoch,
      account: .codexPersonal, machine: original.machine, state: original.state, threadFollow: 1)
    XCTAssertNotEqual(original, changedThread,
      "a /new or /resume may change the followed thread without changing the input state")
    XCTAssertTrue(original.sameRecorder(as: changedThread), "captured rows from before a thread switch still belong to this recorder")
    XCTAssertTrue(original.sameRecorder(as: changedTurn),
      "a disk callback for captured bytes still belongs to its original request after a later turn")
    XCTAssertFalse(original.sameRecorder(as: LimitScreenCaptureContext(monitor: monitor, serviceEpoch: UUID(),
      account: .codexPersonal, machine: original.machine, state: original.state)))
    XCTAssertFalse(original.sameRecorder(as: LimitScreenCaptureContext(monitor: monitor, serviceEpoch: epoch,
      account: .codexWork, machine: original.machine, state: original.state)),
      "an account switch cannot complete the old recorder token")
    let unrelated = PaneScreen(rows: ["unrelated later conversation"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let linesOnly = initial.captureLater(at: Harness.hitAt.addingTimeInterval(2), recorderIsCurrent: true,
      screenIsCurrent: original == changedTurn, screen: { reads += 1; return unrelated }, cliVersion: nil, rolloutPath: nil)
    XCTAssertEqual(linesOnly?.looks.count, 2, "the original log lines keep their file after a later turn")
    XCTAssertTrue(linesOnly?.looks.allSatisfy { $0.screen == nil } == true)
    XCTAssertEqual(reads, 1, "a changed turn, owner key, account, monitor or stopped service forbids the second read")

    let supplement = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: true)
    let absent = LimitScreenCapturePlan.begin(request: supplement, at: Harness.hitAt) { reads += 1; return nil }
    XCTAssertTrue(absent.needsSecondLook)
    XCTAssertNil(absent.capture(second: nil, contextIsCurrent: true, cliVersion: nil, rolloutPath: nil))
    XCTAssertNil(absent.captureLater(at: Harness.hitAt.addingTimeInterval(2), recorderIsCurrent: true, screenIsCurrent: false,
      screen: { reads += 1; return unrelated }, cliVersion: nil, rolloutPath: nil))
    XCTAssertEqual(reads, 2, "an absent natural report starts no delayed retry")
    let visible = LimitScreenCapturePlan.begin(request: supplement, at: Harness.hitAt) { reads += 1; return unrelated }
    XCTAssertEqual(visible.captureLater(at: Harness.hitAt.addingTimeInterval(2), recorderIsCurrent: true,
      screenIsCurrent: true, screen: { unrelated }, cliVersion: nil, rolloutPath: nil)?.looks.count, 2)
  }

  func testImmediateCaptureGateUsesOrderedSignalsAndOwnerTime() {
    let at = Harness.hitAt
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: at)
    let failure = AgentSignal(generation: 1, at: at,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    let request = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: false,
      sourceEventIndex: 0)
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(failure)
    let base: [PaneSignalEvent] = [.signal(failure)]
    XCTAssertTrue(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base, machine: machine),
      "a failure still on screen keeps its known immediate visible first look")
    let equalDetail = AgentSignal(generation: 1, at: at,
      kind: .limitReported(hit))
    XCTAssertTrue(LimitScreenCaptureGate.allowsImmediateRows(for: request,
      events: base + [.signal(equalDetail)], machine: machine),
      "an equal same-turn limit detail does not change the visible turn")
    let differentDetail = AgentSignal(generation: 1, at: at,
      kind: .limitReported(UsageLimitHit(subscription: .codexPersonal, window: .fiveHour,
        resetsAt: Harness.weeklyResetAt, observedAt: at)))
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request,
      events: base + [.signal(differentDetail)], machine: machine))
    let nextTurn = PaneSignalEvent.signal(AgentSignal(generation: 1, at: at,
      kind: .turnStarted(turnID: "next")))
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request,
      events: base + [nextTurn, .signal(equalDetail)], machine: machine),
      "a later turn cannot revive the older failure's screen")
    let visible = PaneScreen(rows: ["limit on the screen"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    var reads = 0
    let immediate = LimitScreenCapturePlan.begin(request: request, at: at,
      screenIsCurrent: LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base, machine: machine)) {
        reads += 1
        return visible
      }
    XCTAssertEqual(immediate.first.screen?.rows, ["limit on the screen"])
    XCTAssertEqual(reads, 1)
    let intervening: [PaneSignalEvent] = [
      .signal(AgentSignal(generation: 1, at: at, kind: .turnStarted(turnID: "next"))),
      .signal(AgentSignal(generation: 1, at: at, kind: .promptRecorded(markers: []))),
      .signal(AgentSignal(generation: 1, at: at, kind: .sessionEnded(reason: "clear"))),
      .signal(AgentSignal(generation: 1, at: at, kind: .turnEnded(TurnEnd(turnID: "next")))),
      .codexThreadSwitched,
    ]
    for later in intervening {
      XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base + [later], machine: machine),
        "a later event invalidates the first sample: \(later)")
    }
    let owner = machine.recordingUserInput(at: at.addingTimeInterval(0.001), isSubmitKey: false)
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base, machine: owner))
    let supplement = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: true,
      sourceEventIndex: 0)
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: supplement, events: base, machine: owner),
      "the visible-only chance must not read after an owner's key")
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: supplement, events: base + [intervening[0]], machine: machine),
      "the visible-only chance must not take a newer turn's rows")
    let tiedOwner = machine.recordingUserInput(at: at, isSubmitKey: false)
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base, machine: tiedOwner))
    let earlierOwner = machine.recordingUserInput(at: at.addingTimeInterval(-1), isSubmitKey: false)
    XCTAssertTrue(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base, machine: earlierOwner))

    let clean = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: false,
      source: .cleanEnd, sourceEventIndex: 0)
    let end = PaneSignalEvent.signal(AgentSignal(generation: 1, at: at, kind: .turnEnded(TurnEnd(turnID: "limited"))))
    XCTAssertTrue(LimitScreenCaptureGate.allowsImmediateRows(for: clean, events: [end], machine: machine))
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: clean, events: [end, .codexThreadSwitched], machine: machine))
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base + [end], machine: machine),
      "the failure's request must not re-anchor to a later clean end")
    XCTAssertFalse(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: base + [.signal(failure)], machine: machine),
      "an identical later failure with the same timestamp is still a later event")
  }

  func testSameDrainFailureAndEqualLimitDetailKeepTheFailuresVisibleLook() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "limited"))
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = AgentSignal(generation: 1, at: pane.now,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    let detail = AgentSignal(generation: 1, at: pane.now, kind: .limitReported(hit))
    pane.sendInOneDrain([failure.kind, detail.kind])
    let request = try XCTUnwrap(pane.recordingRequests.first)
    XCTAssertEqual(request.sourceEventIndex, 0, "the request stays anchored to the failed turn")
    let events: [PaneSignalEvent] = [.signal(failure), .signal(detail)]
    XCTAssertTrue(LimitScreenCaptureGate.allowsImmediateRows(for: request, events: events, machine: pane.machine))
    let screen = PaneScreen(rows: ["visible limit"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let plan = LimitScreenCapturePlan.begin(request: request, at: pane.now,
      screenIsCurrent: LimitScreenCaptureGate.allowsImmediateRows(for: request, events: events, machine: pane.machine)) { screen }
    XCTAssertEqual(plan.first.screen?.rows, ["visible limit"])
  }

  func testDelayedCaptureSkipsFirstRowsWhenTheScreenChangedOrDisconnected() {
    let request = LimitScreenRecordingRequest(id: UUID(), kind: .usageLimit, needsVisibleFirstLook: false)
    let first = PaneScreen(rows: ["limit visible at failure"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let later = PaneScreen(rows: ["unrelated later work"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let plan = LimitScreenCapturePlan.begin(request: request, at: Harness.hitAt) { first }
    var reads = 0
    let capture = plan.captureLater(at: Harness.hitAt.addingTimeInterval(2), recorderIsCurrent: true,
      screenIsCurrent: false, screen: { reads += 1; return later }, cliVersion: nil, rolloutPath: nil)
    XCTAssertNil(capture?.looks.first?.screen, "the first rows are provisional until a current delayed look selects them")
    XCTAssertNil(capture?.looks.last?.screen)
    XCTAssertEqual(reads, 0)
    XCTAssertNil(plan.captureLater(at: Harness.hitAt.addingTimeInterval(2), recorderIsCurrent: false,
      screenIsCurrent: true, screen: { reads += 1; return later }, cliVersion: nil, rolloutPath: nil),
      "a disconnected or replaced monitor cannot save this request")
    XCTAssertEqual(reads, 0)
  }

  func testStopCancellationFreesPendingButRejectsItsLateCallback() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let old = pane.recordingRequests[0]
    pane.stopRecordingService()
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
    pane.completeRecording(old, savedName: "late.txt", hasRows: true)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2, "late completion cannot spend the restarted request")
  }

  func testFailedCleanEndSaveWaitsForAnotherNaturalReport() {
    let (pane, hit) = reportingMidTurn()
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    let failed = pane.recordingRequests[0]
    pane.completeRecording(failed, savedName: nil, hasRows: false)
    pane.ticks(for: 10)
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.send(.limitReported(hit))
    XCTAssertEqual(pane.limitRecordings, 2)
    XCTAssertFalse(pane.recordingRequests[1].needsVisibleFirstLook,
      "there is no lines-only file; this is another first capture")
  }

  func testNaturalNoViewThenVisibleReportKeepsBothImmutableFiles() throws {
    let data = URL(fileURLWithPath: "/private/tmp/corc-i7-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: data) }
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let recorder = CodexLimitRecorder(folder: folder, codexHomes: [], files: LiveCodexLimitFiles(folder: folder), now: { Harness.hitAt })
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let first = try XCTUnwrap(pane.recordingRequests.first)
    let log = data.appendingPathComponent("rollout.jsonl")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"window_minutes":10080,"resets_at":1791817200}}}}"#
      .appending("\n").write(to: log, atomically: true, encoding: .utf8)
    let absent = CodexLimitCapture(kind: first.kind, at: pane.now, cliVersion: "0.164.0", looks: [
      .init(name: "at-the-limit", at: pane.now, screen: nil),
      .init(name: "a-moment-later", at: pane.now.addingTimeInterval(2), screen: nil),
    ], rolloutPath: log.path)
    let rowless = try XCTUnwrap(save(recorder, absent))
    pane.completeRecording(first, savedName: rowless, hasRows: false)
    let lineText = try String(contentsOf: folder.appendingPathComponent(rowless), encoding: .utf8)
    XCTAssertTrue(lineText.contains(#""used_percent":100"#), lineText)
    XCTAssertFalse(lineText.contains("01|"))

    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let second = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(second.needsVisibleFirstLook)
    let noViewPlan = LimitScreenCapturePlan(request: second, first: absent.looks[0])
    XCTAssertNil(noViewPlan.capture(second: absent.looks[1], contextIsCurrent: true,
      cliVersion: "0.164.0", rolloutPath: log.path), "repeated absent views make no rowless files")
    let screen = PaneScreen(rows: ["usage limit on screen"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let visible = CodexLimitCapture(kind: second.kind, at: pane.now, cliVersion: "0.164.0", looks: [
      .init(name: "at-the-limit", at: pane.now, screen: screen),
      .init(name: "a-moment-later", at: pane.now.addingTimeInterval(2), screen: screen),
    ], rolloutPath: log.path)
    let visiblePlan = LimitScreenCapturePlan(request: second, first: visible.looks[0])
    let finalCapture = try XCTUnwrap(visiblePlan.captureLater(at: pane.now.addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: true, screen: { screen },
      cliVersion: "0.164.0", rolloutPath: log.path))
    let finalName = try XCTUnwrap(save(recorder, finalCapture))
    pane.completeRecording(second, savedName: finalName, hasRows: true)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertEqual(names.filter { $0.hasSuffix(".txt") }.count, 2)
    XCTAssertTrue(names.contains(rowless))
    XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent(finalName), encoding: .utf8).contains("01|usage limit on screen"))
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  func testFortyFiveDriftingNaturalReportsKeepOneRowlessFileAndOneVisibleSupplement() throws {
    for failed in [false, true] {
      let data = URL(fileURLWithPath: "/private/tmp/corc-drift-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: data) }
      let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
      let recorder = CodexLimitRecorder(folder: folder, codexHomes: [],
        files: LiveCodexLimitFiles(folder: folder), now: { Harness.hitAt })
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      var handled = 0
      var originalName: String?
      var originalText: String?

      func naturalTurn(_ number: Int) {
        let turnID = "drift-file-\(number)"
        let reset = Harness.weeklyResetAt.addingTimeInterval(Double(number) * 31 * 60)
        pane.advance(by: 30)
        pane.send(.turnStarted(turnID: turnID))
        pane.advance(by: 1)
        let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
          resetsAt: reset, observedAt: pane.now)
        if failed {
          pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
          pane.send(.promptSubmitted(promptID: turnID, markers: []))
          pane.send(.turnEnded(TurnEnd(promptID: turnID)))
          pane.advance(by: 30)
        } else {
          pane.send(.limitReported(hit))
          pane.advance(by: 30)
          pane.send(.turnEnded(TurnEnd(turnID: turnID)))
        }
      }

      for turn in 0..<45 {
        naturalTurn(turn)
        if pane.recordingRequests.count > handled {
          let request = pane.recordingRequests[handled]
          handled += 1
          if turn == 0 {
            let absent = CodexLimitCapture(kind: request.kind, at: pane.now, cliVersion: nil,
              looks: [.init(name: "at-the-limit", at: pane.now, screen: nil),
                .init(name: "a-moment-later", at: pane.now, screen: nil)], rolloutPath: nil)
            originalName = try XCTUnwrap(save(recorder, absent))
            pane.completeRecording(request, savedName: originalName, hasRows: false)
            originalText = try String(contentsOf: folder.appendingPathComponent(try XCTUnwrap(originalName)), encoding: .utf8)
          } else {
            XCTAssertTrue(request.needsVisibleFirstLook, "report \(turn), failed=\(failed)")
            let plan = LimitScreenCapturePlan.begin(request: request, at: pane.now) { nil }
            XCTAssertNil(plan.capture(second: nil, contextIsCurrent: true,
              cliVersion: nil, rolloutPath: nil))
            pane.completeRecording(request, savedName: nil, hasRows: false)
          }
        }
        XCTAssertLessThanOrEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
      }
      XCTAssertEqual(handled, 45, "each natural report retained its immediate visible chance")
      naturalTurn(45)
      let supplement = try XCTUnwrap(pane.recordingRequests.last)
      XCTAssertEqual(pane.recordingRequests.count, 46)
      XCTAssertTrue(supplement.needsVisibleFirstLook)
      let screen = PaneScreen(rows: ["limit still visible"], cursorRow: 0, cursorColumn: 0,
        isCursorVisible: true, isAlternateScreen: true)
      let plan = LimitScreenCapturePlan.begin(request: supplement, at: pane.now) { screen }
      let capture = try XCTUnwrap(plan.captureLater(at: pane.now.addingTimeInterval(2),
        recorderIsCurrent: true, screenIsCurrent: true, screen: { screen },
        cliVersion: nil, rolloutPath: nil))
      let visibleName = try XCTUnwrap(save(recorder, capture))
      pane.completeRecording(supplement, savedName: visibleName, hasRows: true)
      naturalTurn(46)
      XCTAssertEqual(pane.recordingRequests.count, 46, "visible completion spends only its own role")
      let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
      XCTAssertEqual(names.filter { $0.hasSuffix(".txt") }.count, 2)
      XCTAssertTrue(names.contains(try XCTUnwrap(originalName)))
      XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(try XCTUnwrap(originalName)), encoding: .utf8), originalText)
      XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent(visibleName), encoding: .utf8).contains("01|limit still visible"))
    }
  }

  private final class RecordingOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: String?
    var name: String? { lock.withLock { saved } }
    func set(_ outcome: CodexLimitRecorder.Outcome) {
      if case .saved(let name) = outcome { lock.withLock { saved = name } }
    }
  }

  private func save(_ recorder: CodexLimitRecorder, _ capture: CodexLimitCapture) -> String? {
    let done = expectation(description: "recorder completed")
    let outcome = RecordingOutcome()
    recorder.record(capture) { result in
      outcome.set(result)
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    return outcome.name
  }

  private func cleanTurn(_ pane: Harness) {
    pane.advance(by: 60)
    pane.send(.promptSubmitted(promptID: "p3", markers: []))
    pane.send(.turnEnded(TurnEnd(promptID: "p3")))
    pane.advance(by: 60)
  }

  /// A turn that fails on this limit, as Codex's one record says it (`CodexRolloutLine.signal`: its window and reset come with the failure).
  private func failsOn(_ pane: Harness, window: UsageLimitWindow, resetsAt: Date?) {
    pane.send(.turnStarted())
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: window, resetsAt: resetsAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
  }

  // MARK: F3: a limit reported mid-turn

  /// A pane whose turn `t2` reports the weekly limit in a token count, 10 minutes before that turn is over.
  private func reportingMidTurn(window: UsageLimitWindow = .weekly, resetsAt: Date? = Harness.weeklyResetAt) -> (pane: Harness, hit: UsageLimitHit) {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "t2"))
    let hit = UsageLimitHit(subscription: .codexPersonal, window: window, resetsAt: resetsAt, observedAt: pane.now)
    pane.send(.limitReported(hit))
    return (pane, hit)
  }

  /// ⟲ F3: the turn runs on, so its screen shows work: no look yet. When it fails, one look, at the failure's own screen.
  func testALimitReportedMidTurnRecordsWhenThatTurnFails() {
    let (pane, hit) = reportingMidTurn()
    XCTAssertEqual(pane.limitRecordings, 0, "mid-turn")
    XCTAssertNotNil(pane.banner, "the banner doesn't wait for it")
    pane.ticks(for: 600)
    XCTAssertEqual(pane.limitRecordings, 0, "still mid-turn")
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.recordedKinds, [.usageLimit])
    pane.ticks(for: 600)
    XCTAssertEqual(pane.limitRecordings, 1, "once")
  }

  /// ⟲ F3: a clean end records too: the first real hit's shape is unknown, the CLI named a limit, and the key caps the cost.
  func testALimitReportedMidTurnRecordsWhenThatTurnEndsClean() {
    let (pane, _) = reportingMidTurn()
    pane.advance(by: 600)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.recordedKinds, [.usageLimit])
    pane.ticks(for: 600)
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ F3: the turn's abort ends it as well.
  func testALimitReportedMidTurnRecordsWhenThatTurnIsAborted() {
    let (pane, _) = reportingMidTurn()
    pane.advance(by: 600)
    pane.send(.turnAborted(turnID: "t2"))
    XCTAssertEqual(pane.recordedKinds, [.usageLimit])
  }

  /// ⟲ F3: a turn nested in the limit's own isn't that turn's end: only its own end looks.
  func testANestedTurnsEndIsNotTheLimitTurnsEnd() {
    let (pane, _) = reportingMidTurn()
    pane.send(.turnStarted(turnID: "child"))
    pane.send(.turnEnded(TurnEnd(turnID: "child")))
    XCTAssertEqual(pane.limitRecordings, 0)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ N2, corc's ruling: a failure and the next turn's start in one drain still save the failure's look: Codex's own recovery on a real account, and that hit's log lines. Its next failure on the same limit saves none.
  func testAFailedTurnLooksEvenIfTheNextTurnStartsInTheSameDrain() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    pane.send(.turnStarted(turnID: "t2"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let failure = AgentSignal(generation: 1, at: pane.now,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    let nextStart = AgentSignal(generation: 1, at: pane.now, kind: .turnStarted(turnID: "t3"))
    pane.sendInOneDrain([failure.kind, nextStart.kind])
    XCTAssertEqual(pane.recordedKinds, [.usageLimit])
    let request = try XCTUnwrap(pane.recordingRequests.first)
    XCTAssertEqual(request.source, .failedTurn)
    XCTAssertEqual(request.sourceEventIndex, 0)
    let events: [PaneSignalEvent] = [.signal(failure), .signal(nextStart)]
    let data = URL(fileURLWithPath: "/private/tmp/corc-stale-screen-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: data) }
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let log = data.appendingPathComponent("rollout.jsonl")
    try #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"window_minutes":10080,"resets_at":1791817200}}}}"#
      .appending("\n").write(to: log, atomically: true, encoding: .utf8)
    let originalLogEnd = CodexLimitRecording.rolloutLength(at: log.path)
    let recorder = CodexLimitRecorder(folder: folder, codexHomes: [], files: LiveCodexLimitFiles(folder: folder), now: { Harness.hitAt })
    var reads = 0
    var screen = PaneScreen(rows: ["unrelated next turn"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    let screenProvider: () -> PaneScreen? = { reads += 1; return screen }
    let allowed = LimitScreenCaptureGate.allowsImmediateRows(for: request, events: events, machine: pane.machine)
    XCTAssertFalse(allowed, "the later start has the same timestamp, so event order matters")
    let plan = LimitScreenCapturePlan.begin(request: request, at: pane.now, screenIsCurrent: allowed, screen: screenProvider)
    pane.noteFirstLook(request, hasRows: plan.first.screen?.rows.isEmpty == false)
    let capture = try XCTUnwrap(plan.captureLater(at: pane.now.addingTimeInterval(2), recorderIsCurrent: true,
      screenIsCurrent: allowed, screen: screenProvider, cliVersion: "0.164.0", rolloutPath: log.path,
      rolloutByteLimit: originalLogEnd))
    XCTAssertEqual(reads, 0, "neither look may read the next turn")
    let again = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    let writer = try FileHandle(forWritingTo: log)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data((#"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100,"window_minutes":10080,"resets_at":1799999999}}}}"# + "\n").utf8))
    try writer.close()
    screen = PaneScreen(rows: ["real limit now visible"], cursorRow: 0, cursorColumn: 0,
      isCursorVisible: true, isAlternateScreen: true)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(again), turnID: "t3")))
    XCTAssertEqual(pane.limitRecordings, 2, "B's natural failure must get its own visible opportunity while A is pending")
    guard pane.limitRecordings == 2 else { return }
    let supplement = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(supplement.needsVisibleFirstLook)
    let secondFailure = AgentSignal(generation: 1, at: pane.now,
      kind: .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(again))))
    let secondRowsAreCurrent = LimitScreenCaptureGate.allowsImmediateRows(
      for: supplement, events: [.signal(secondFailure)], machine: pane.machine)
    XCTAssertTrue(secondRowsAreCurrent, "B's failure is the last event at its own first opportunity")
    let visible = LimitScreenCapturePlan.begin(request: supplement, at: pane.now,
      screenIsCurrent: secondRowsAreCurrent, screen: screenProvider)
    let savedVisible = try XCTUnwrap(visible.captureLater(at: pane.now.addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: true, screen: screenProvider,
      cliVersion: "0.164.0", rolloutPath: log.path))
    let visibleName = try XCTUnwrap(save(recorder, savedVisible))
    pane.completeRecording(supplement, savedName: visibleName, hasRows: true)
    let linesName = try XCTUnwrap(save(recorder, capture))
    pane.completeRecording(request, savedName: linesName, hasRows: false)
    let original = try String(contentsOf: folder.appendingPathComponent(linesName), encoding: .utf8)
    XCTAssertTrue(original.contains(#""used_percent":100"#), original)
    XCTAssertTrue(original.contains("1791817200"), original)
    XCTAssertFalse(original.contains("1799999999"), "A's queued write must exclude B's later log line")
    XCTAssertFalse(original.contains("unrelated next turn"), original)
    XCTAssertFalse(original.contains("01|"), original)
    XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(linesName), encoding: .utf8), original,
      "the first file is immutable")
    XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent(visibleName), encoding: .utf8)
      .contains("01|real limit now visible"))
  }

  /// Review 1: A's ordinary rows are provisional. B can fail before A's delayed
  /// look or disk callback, and B's own delayed screen is the one saved.
  func testOrdinaryFirstRowsDoNotHideTheNextFailedTurnsVisibleLimit() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let a = try XCTUnwrap(pane.recordingRequests.first)
    let ordinary = PaneScreen(rows: ["ordinary output before the limit draws"], cursorRow: 0,
      cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let aPlan = LimitScreenCapturePlan.begin(request: a, at: pane.now) { ordinary }
    pane.noteFirstLook(a, hasRows: true)

    pane.send(.turnStarted(turnID: "B"))
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.recordingRequests.count, 2, "A's ordinary first rows cannot suppress B")
    let b = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertTrue(b.needsVisibleFirstLook)
    XCTAssertTrue(b.preserveMetadata)
    let aCapture = try XCTUnwrap(aPlan.captureLater(at: pane.now, recorderIsCurrent: true,
      screenIsCurrent: false, screen: { XCTFail("A must not read B's screen"); return ordinary },
      cliVersion: nil, rolloutPath: nil))
    XCTAssertTrue(aCapture.looks.allSatisfy { $0.screen == nil }, "A is lines only")

    let limit = PaneScreen(rows: ["B's actual visible limit"], cursorRow: 0,
      cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let bPlan = LimitScreenCapturePlan.begin(request: b, at: pane.now) { ordinary }
    pane.noteFirstLook(b, hasRows: true)
    let bCapture = try XCTUnwrap(bPlan.captureLater(at: pane.now.addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: true, screen: { limit },
      cliVersion: nil, rolloutPath: nil))
    XCTAssertNil(bCapture.looks.first?.screen, "B's pre-limit rows are not selected")
    XCTAssertEqual(bCapture.looks.last?.screen?.rows, ["B's actual visible limit"])
    XCTAssertTrue(pane.selectRecording(b, hasRows: true))
    pane.completeRecording(a, savedName: "a-lines.txt", hasRows: false)
    pane.completeRecording(b, savedName: "b-visible.txt", hasRows: true)
    pane.send(.turnStarted(turnID: "C"))
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.recordingRequests.count, 2, "the physical screen was saved once")
  }

  /// Review 2: A's first look has no rows, but its delayed look selects the
  /// visible screen before its disk callback. B retains its failed-turn metadata.
  func testDelayedVisibleSelectionPreventsDuplicateVisibleFilesWhileSaveIsPending() throws {
    let data = URL(fileURLWithPath: "/private/tmp/corc-visible-reservation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: data) }
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let log = data.appendingPathComponent("rollout.jsonl")
    let aID = "11111111-1111-4111-8111-111111111111"
    let bID = "22222222-2222-4222-8222-222222222222"
    func failureLine(_ id: String, _ stamp: String) -> String {
      #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","error":{"codex_error_info":"usage_limit_exceeded","message":"usage limit"}}}"# + "\n"
    }
    let aLine = failureLine(aID, "2026-11-21T00:00:01Z")
    let bLine = failureLine(bID, "2026-11-21T00:00:02Z")
    try aLine.write(to: log, atomically: false, encoding: .utf8)
    let aBound = UInt64(aLine.utf8.count)
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let a = try XCTUnwrap(pane.recordingRequests.first)
    let aPlan = LimitScreenCapturePlan.begin(request: a, at: pane.now) { nil }
    pane.noteFirstLook(a, hasRows: false)
    let visible = PaneScreen(rows: ["A's limit is now visible"], cursorRow: 0,
      cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let aCapture = try XCTUnwrap(aPlan.captureLater(at: pane.now.addingTimeInterval(2),
      recorderIsCurrent: true, screenIsCurrent: true, screen: { visible },
      cliVersion: nil, rolloutPath: log.path, rolloutByteLimit: aBound))
    XCTAssertTrue(pane.selectRecording(a, hasRows: true), "selection happens before the disk callback")

    pane.send(.turnStarted(turnID: "B"))
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.recordingRequests.count, 2)
    let b = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertFalse(b.linesOnly, "B can keep its visible candidate until A's save finishes")
    let writer = try FileHandle(forWritingTo: log)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(bLine.utf8))
    try writer.close()
    var reads = 0
    let bPlan = LimitScreenCapturePlan.begin(request: b, at: pane.now) {
      reads += 1
      return visible
    }
    XCTAssertEqual(reads, 1, "B takes its own provisional first look")
    let bCapture = try XCTUnwrap(b.linesOnly
      ? bPlan.capture(second: nil, contextIsCurrent: true,
        cliVersion: nil, rolloutPath: log.path, rolloutByteLimit: UInt64(aLine.utf8.count + bLine.utf8.count))
      : bPlan.captureLater(at: pane.now.addingTimeInterval(2), recorderIsCurrent: true,
        screenIsCurrent: true, screen: { visible }, cliVersion: nil, rolloutPath: log.path,
        rolloutByteLimit: UInt64(aLine.utf8.count + bLine.utf8.count)))
    let bHasRows = bCapture.looks.contains { $0.screen?.rows.isEmpty == false }
    XCTAssertFalse(pane.selectRecording(b, hasRows: bHasRows), "B waits for A's visible save")
    let bLines = bCapture.withoutRows()
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let recorder = CodexLimitRecorder(folder: folder, codexHomes: [], files: LiveCodexLimitFiles(folder: folder), now: { Harness.hitAt })
    let aName = try XCTUnwrap(save(recorder, aCapture))
    pane.completeRecording(a, savedName: aName, hasRows: true)
    let bName = try XCTUnwrap(save(recorder, bLines))
    pane.completeRecording(b, savedName: bName, hasRows: false)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    XCTAssertEqual(names.count, 2)
    let aText = try String(contentsOf: folder.appendingPathComponent(aName), encoding: .utf8)
    let bText = try String(contentsOf: folder.appendingPathComponent(bName), encoding: .utf8)
    XCTAssertTrue(aText.contains("01|A's limit is now visible"))
    XCTAssertFalse(aText.contains(bID), "A's frozen bound excludes B")
    XCTAssertEqual([aText, bText].filter { $0.contains("01|") }.count, 1,
      "one physical episode writes only one visible file")
    XCTAssertFalse(bText.contains("01|"), "B keeps only its own typed metadata")
    XCTAssertTrue(bText.contains(bID), "B's distinct failed-turn metadata survives")
  }

  func testFailedOlderVisibleSaveLeavesLaterFailuresSelectedRowsEligible() throws {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let a = try XCTUnwrap(pane.recordingRequests.first)
    pane.noteFirstLook(a, hasRows: false)
    XCTAssertTrue(pane.selectRecording(a, hasRows: true), "A reserves visible rows while its save runs")

    pane.send(.turnStarted(turnID: "B"))
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let b = try XCTUnwrap(pane.recordingRequests.last)
    XCTAssertFalse(b.linesOnly)
    pane.noteFirstLook(b, hasRows: true)
    XCTAssertFalse(pane.selectRecording(b, hasRows: true), "B must wait for A's disk outcome")
    pane.completeRecording(a, savedName: nil, hasRows: true)
    XCTAssertTrue(pane.selectRecording(b, hasRows: true), "A failed, so B's frozen rows may be saved")
    pane.completeRecording(b, savedName: "b-visible.txt", hasRows: true)

    pane.send(.turnStarted(turnID: "C"))
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.recordingRequests.count, 2, "B's success spends this physical screen once")
  }

  func testASecondNaturalTurnCanReserveVisibleRowsWhileEitherRoleOwnsTheRowlessWrite() {
    for firstFailed in [false, true] {
      for secondFailed in [false, true] {
        let pane: Harness
        if firstFailed {
          pane = Harness(.codexPersonal)
          pane.ranOneTurn()
          pane.advance(to: Harness.hitAt)
          failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
        } else {
          pane = reportingMidTurn().pane
          pane.send(.turnEnded(TurnEnd(turnID: "t2")))
        }
        let first = pane.recordingRequests[0]
        pane.noteFirstLook(first, hasRows: false)
        pane.send(.turnStarted(turnID: "next"))
        let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
          resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
        if secondFailed {
          pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: "next")))
        } else {
          pane.send(.limitReported(hit))
          pane.send(.turnEnded(TurnEnd(turnID: "next")))
        }
        let label = "same timestamp, firstFailed=\(firstFailed), secondFailed=\(secondFailed)"
        XCTAssertEqual(pane.limitRecordings, 2, label)
        guard pane.limitRecordings == 2 else { continue }
        let second = pane.recordingRequests[1]
        XCTAssertTrue(second.needsVisibleFirstLook, label)
        pane.completeRecording(second, savedName: "second-visible.txt", hasRows: true)
        pane.completeRecording(first, savedName: "first-lines.txt", hasRows: false)
        pane.advance(by: 1)
        pane.send(.turnStarted(turnID: "duplicate-check"))
        pane.advance(by: 1)
        let duplicate = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
          resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
        if secondFailed {
          pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(duplicate))))
        } else {
          pane.send(.limitReported(duplicate))
          pane.send(.turnEnded(TurnEnd(turnID: "duplicate-check")))
        }
        XCTAssertEqual(pane.limitRecordings, 2, "a late rowless callback cannot unspend the visible role: \(label)")
      }
    }
  }

  func testPendingVisibleAttemptCoalescesDuplicatesAndRetriesOnlyAfterAnotherNaturalReport() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    let first = pane.recordingRequests[0]
    pane.noteFirstLook(first, hasRows: false)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(
      UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))))
    XCTAssertEqual(pane.limitRecordings, 1, "a duplicate report from A is not B's turn")
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
    let visible = pane.recordingRequests[1]
    XCTAssertTrue(visible.needsVisibleFirstLook)
    pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))
    pane.ticks(for: 10)
    XCTAssertEqual(pane.limitRecordings, 2, "duplicate reports and ticks cannot start another read")
    pane.completeRecording(visible, savedName: nil, hasRows: false)
    pane.completeRecording(first, savedName: "original-lines.txt", hasRows: false)
    pane.ticks(for: 10)
    XCTAssertEqual(pane.limitRecordings, 2, "failed disk or absent rows wait for natural evidence")
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 3)
    XCTAssertTrue(pane.recordingRequests[2].needsVisibleFirstLook)
  }

  func testSavedFailureUsesTurnIDAndTreatsMissingIDsConservatively() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    func failure(_ id: String?) -> AgentSignal.Kind {
      .turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit), turnID: id))
    }
    pane.send(failure("A"))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.completeRecording(pane.recordingRequests[0], savedName: "a-lines.txt", hasRows: false)
    pane.send(failure("A"))
    pane.send(failure(nil))
    XCTAssertEqual(pane.limitRecordings, 1, "an unnamed report cannot prove a new turn")
    pane.send(failure("B"))
    XCTAssertEqual(pane.limitRecordings, 2, "a distinct CLI turn id can prove a new failure")
    XCTAssertTrue(pane.recordingRequests[1].needsVisibleFirstLook)
  }

  /// ⟲ A report whose clean end and resume came in one drain costs no look: the pane has moved on, and no failure was there to see. Its next failure looks.
  func testACleanEndThatResumedInTheSameDrainSpendsNoLook() {
    let (pane, _) = reportingMidTurn()
    pane.advance(by: 1)
    pane.sendInOneDrain([.turnEnded(TurnEnd(turnID: "t2")), .turnStarted(turnID: "t3")])
    XCTAssertEqual(pane.limitRecordings, 0)
    pane.advance(by: 1)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  // MARK: N1: a look at a clean end or an abort never uses up a failure's file

  /// A completed clean-end look leaves the failure role's visible key available.
  func testAReportThenACleanEndThenAFailureGivesTwoFiles() {
    let (pane, _) = reportingMidTurn()
    pane.advance(by: 60)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.completeRecording(pane.recordingRequests[0], savedName: "end-visible.txt", hasRows: true)
    pane.advance(by: 60)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  /// The same with an abort.
  func testAReportThenAnAbortThenAFailureGivesTwoFiles() {
    let (pane, _) = reportingMidTurn()
    pane.advance(by: 5)
    pane.send(.turnAborted(turnID: "t2"))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.completeRecording(pane.recordingRequests[0], savedName: "abort-visible.txt", hasRows: true)
    pane.advance(by: 30)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  /// A later clean end on the same physical limit does not write another visible screen.
  func testAFailuresVisibleLookCoversACleanEndsPhysicalScreen() {
    let (pane, hit) = reportingMidTurn()
    pane.advance(by: 1)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.completeRecording(pane.recordingRequests[0], savedName: "failure-visible.txt", hasRows: true)
    pane.advance(by: 1)
    pane.send(.turnStarted(turnID: "t3"))
    pane.advance(by: 1)
    pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))
    pane.advance(by: 1)
    pane.send(.turnEnded(TurnEnd(turnID: "t3")))
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ `(unknown, nil)` at a clean end, a real failure 3 days later with the same nothing: two files.
  func testAnUnknownCleanEndThenAFailureDaysLaterGivesTwoFiles() {
    let (pane, _) = reportingMidTurn(window: .unknown, resetsAt: nil)
    pane.advance(by: 60)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.advance(by: 3 * 86_400)
    failsOn(pane, window: .unknown, resetsAt: nil)
    XCTAssertEqual(pane.limitRecordings, 2)
  }

  /// ⟲ Two failures on one key: one file, however far apart, with a reset to say they're one limit.
  func testTwoFailuresOnOneKeyGiveOneFile() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    pane.advance(by: LimitWatchPane.noResetLookSpan + 3_600)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ N1: a key with no reset stands 5 hours, on each list: a second short, one file; at 5 hours, another. Past that it records again.
  func testAKeyWithNoResetStandsFiveHours() {
    let failures = Harness(.codexPersonal)
    failures.ranOneTurn()
    failures.advance(to: Harness.hitAt)
    failsOn(failures, window: .unknown, resetsAt: nil)
    XCTAssertEqual(failures.limitRecordings, 1)
    let looked = failures.now
    failures.advance(to: looked.addingTimeInterval(LimitWatchPane.noResetLookSpan - 2))
    failsOn(failures, window: .unknown, resetsAt: nil)
    XCTAssertEqual(failures.limitRecordings, 1, "a second short")
    failures.advance(to: looked.addingTimeInterval(LimitWatchPane.noResetLookSpan - 1))
    failsOn(failures, window: .unknown, resetsAt: nil)
    XCTAssertEqual(failures.limitRecordings, 2, "at 5 hours")

    let (ends, _) = reportingMidTurn(window: .unknown, resetsAt: nil)
    ends.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(ends.limitRecordings, 1)
    let saved = ends.now
    func cleanReport(_ turn: String, endingAt end: TimeInterval) {
      ends.advance(to: saved.addingTimeInterval(end - 0.5))
      ends.send(.turnStarted(turnID: turn))
      ends.advance(to: saved.addingTimeInterval(end))
      ends.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: ends.now)))
      XCTAssertTrue(ends.watch.isWaiting, "a report the watch took")
      ends.send(.turnEnded(TurnEnd(turnID: turn)))
    }
    cleanReport("t3", endingAt: LimitWatchPane.noResetLookSpan - 1)
    XCTAssertEqual(ends.limitRecordings, 1, "a second short")
    cleanReport("t4", endingAt: LimitWatchPane.noResetLookSpan)
    XCTAssertEqual(ends.limitRecordings, 2, "at 5 hours")
  }

  /// ⟲ A later report fills in what the running turn's first left out: the end's look files under what it named, so that limit's next clean end saves none.
  func testALaterReportNamesAnEndLooksKey() {
    let (pane, _) = reportingMidTurn(window: .unknown, resetsAt: nil)
    pane.advance(by: 1)
    pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
    pane.advance(by: 60)
    pane.send(.turnStarted(turnID: "t3"))
    pane.advance(by: 1)
    pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)))
    XCTAssertTrue(pane.watch.isWaiting, "a report the watch took")
    pane.send(.turnEnded(TurnEnd(turnID: "t3")))
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ N6: a failed turn whose message names a limit, its word saying nothing: the same `.other` look. A message that doesn't: nothing.
  func testAFailedTurnsMessageCanNameALimit() {
    let named = Harness(.codexPersonal)
    named.ranOneTurn()
    named.send(.turnStarted())
    named.send(.turnFailed(TurnFailure(error: "other", kind: .other, message: "You hit a rate limit.")))
    XCTAssertEqual(named.recordedKinds, [.otherFailure])
    let other = Harness(.codexPersonal)
    other.ranOneTurn()
    other.send(.turnStarted())
    other.send(.turnFailed(TurnFailure(error: "other", kind: .other, message: "The stream broke.")))
    XCTAssertEqual(other.limitRecordings, 0)
    let camel = Harness(.codexPersonal)
    camel.ranOneTurn()
    camel.send(.turnStarted())
    camel.send(.turnFailed(TurnFailure(error: "usageLimitExceededV2", kind: .other)))
    XCTAssertEqual(camel.recordedKinds, [.otherFailure], "a renamed word")
  }

  // MARK: F4: no ordinary screen saved over and over

  /// ⟲ F4: one file per pane per window and reset, however many turns keep saying so. A reset a few seconds off is the same one.
  func testOneFilePerWindowAndReset() {
    let (pane, hit) = reportingMidTurn()
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    XCTAssertEqual(pane.limitRecordings, 1)
    for turn in 0..<45 {
      pane.advance(by: 30)
      pane.send(.turnStarted(turnID: "t\(turn + 3)"))
      pane.advance(by: 1)
      let nearby = Harness.weeklyResetAt.addingTimeInterval(TimeInterval(turn % 5))
      let report = UsageLimitHit(subscription: hit.subscription, window: hit.window, resetsAt: nearby, observedAt: pane.now)
      pane.send(.limitReported(report))
      pane.advance(by: 30)
      pane.send(.turnEnded(TurnEnd(turnID: "t\(turn + 3)")))
    }
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// A moving estimate can cross the usual reset tolerance on every turn. A burst of reports
  /// from one pane still represents one opportunity to see that limit, per kind of look.
  func testDriftingResetsDoNotSaveOneScreenPerTurn() {
    for fails in [false, true] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      for turn in 0..<45 {
        let turnID = "drift-\(turn)"
        let reset = Harness.weeklyResetAt.addingTimeInterval(Double(turn) * 31 * 60)
        pane.advance(by: 30)
        pane.send(.turnStarted(turnID: turnID))
        pane.advance(by: 1)
        let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: pane.now)
        if fails {
          pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
          pane.send(.promptSubmitted(promptID: turnID, markers: []))
          pane.send(.turnEnded(TurnEnd(promptID: turnID)))
          pane.advance(by: 30)
        } else {
          pane.send(.limitReported(hit))
          pane.advance(by: 30)
          pane.send(.turnEnded(TurnEnd(turnID: turnID)))
        }
      }
      XCTAssertEqual(pane.limitRecordings, 1, fails ? "failed turns" : "completed turns")
    }
  }

  func testDriftMustHaveTwoFutureResetsAndAForwardObservationClock() {
    for clockMovedBack in [false, true] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      let first = pane.now.addingTimeInterval(60)
      failsOn(pane, window: .weekly, resetsAt: first)
      pane.send(.promptSubmitted(promptID: "clear-failure", markers: []))
      pane.send(.turnEnded(TurnEnd(promptID: "clear-failure")))
      let nextRecordAt = pane.now.addingTimeInterval(30)
      pane.advance(by: clockMovedBack ? -30 : 30)
      let changed = first.addingTimeInterval(clockMovedBack ? 3600 : -3600)
      // The CLI recorded these in order. A change to the Mac's clock during the drain
      // affects the recorder's observation time, independently of the timestamps in the log.
      pane.send(.turnStarted(), at: nextRecordAt)
      let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
        resetsAt: changed, observedAt: nextRecordAt)
      pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))), at: nextRecordAt)
      XCTAssertEqual(pane.limitRecordings, 2, clockMovedBack ? "observation clock went back" : "incoming reset is past")
    }
  }

  func testResetDriftFollowsOnlyTheLatestSampleForItsWindowAndRole() {
    for failed in [true, false] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      let first = Harness.weeklyResetAt
      for (turn, delta) in [7 * 86400, 0, 7 * 86400 + 31 * 60].enumerated() {
        let reset = first.addingTimeInterval(Double(delta))
        if failed {
          failsOn(pane, window: .weekly, resetsAt: reset)
          cleanTurn(pane)
        } else {
          let id = "changed-\(turn)"
          pane.send(.turnStarted(turnID: id))
          pane.advance(by: 1)
          let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: reset, observedAt: pane.now)
          pane.send(.limitReported(hit))
          pane.advance(by: 30)
          pane.send(.turnEnded(TurnEnd(turnID: id)))
          pane.advance(by: 30)
        }
      }
      XCTAssertEqual(pane.limitRecordings, 3, failed ? "failed turns" : "completed turns")
    }
  }

  func testLateCallbacksCannotRollBackAnInterleavedAbruptEpisode() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let reset = Harness.weeklyResetAt
    failsOn(pane, window: .weekly, resetsAt: reset.addingTimeInterval(7 * 86_400))
    let old = pane.recordingRequests[0]
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: reset)
    let current = pane.recordingRequests[1]
    pane.completeRecording(current, savedName: "current-lines.txt", hasRows: false)
    pane.completeRecording(old, savedName: "old-visible.txt", hasRows: true)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: reset.addingTimeInterval(7 * 86_400 + 31 * 60))
    XCTAssertEqual(pane.recordingRequests.count, 3,
      "the late old callback cannot move the latest episode's cursor")
    XCTAssertFalse(pane.recordingRequests[2].needsVisibleFirstLook,
      "the current episode's rowless file is for the other reset")
    pane.completeRecording(pane.recordingRequests[2], savedName: nil, hasRows: false)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: reset)
    XCTAssertEqual(pane.recordingRequests.count, 4)
    XCTAssertTrue(pane.recordingRequests[3].needsVisibleFirstLook,
      "an exact return may supplement its own immutable rowless file")
  }

  func testAHourOfDriftDoesNotHideAnAbruptResetChange() {
    for window in [UsageLimitWindow.weekly, .fiveHour] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.advance(to: Harness.hitAt)
      let initial = pane.now.addingTimeInterval(2 * 3600)
      failsOn(pane, window: window, resetsAt: initial)
      cleanTurn(pane)
      failsOn(pane, window: window, resetsAt: initial.addingTimeInterval(31 * 60))
      XCTAssertEqual(pane.limitRecordings, 1)
      cleanTurn(pane)
      let interval: TimeInterval = window == .weekly ? 7 * 86_400 : 5 * 3600
      failsOn(pane, window: window, resetsAt: initial.addingTimeInterval(interval))
      XCTAssertEqual(pane.limitRecordings, 2, "new reset far from the most recent estimate")
    }
  }

  func testReverseDriftAndReturningToTheOriginalHint() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let initial = Harness.weeklyResetAt
    for minutes in [0, -31, -62, -93, 0, -124] {
      cleanTurn(pane)
      failsOn(pane, window: .weekly, resetsAt: initial.addingTimeInterval(Double(minutes * 60)))
    }
    XCTAssertEqual(pane.limitRecordings, 1, "returning to the original hint did not rewind the drift cursor")
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: initial.addingTimeInterval(-250 * 60))
    XCTAssertEqual(pane.limitRecordings, 2, "a large backward step gets another sample")
  }

  func testDriftSuppressionNeedsAKnownWindowAndBothResetTimes() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let reset = Harness.weeklyResetAt
    let reports: [(UsageLimitWindow, Date?)] = [
      (.unknown, reset), (.unknown, reset.addingTimeInterval(31 * 60)),
      (.fiveHour, nil), (.fiveHour, reset), (.weekly, reset),
    ]
    for (window, hint) in reports {
      failsOn(pane, window: window, resetsAt: hint)
      cleanTurn(pane)
    }
    XCTAssertEqual(pane.limitRecordings, reports.count)
  }

  func testChangedResetCanRecordAgainAfterTheSampleHourOrOriginalReset() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let initialReset = pane.now.addingTimeInterval(3 * 3600)
    failsOn(pane, window: .fiveHour, resetsAt: initialReset)
    let firstLook = pane.now
    cleanTurn(pane)
    pane.advance(to: firstLook.addingTimeInterval(3600 - 2))
    failsOn(pane, window: .fiveHour, resetsAt: initialReset.addingTimeInterval(-31 * 60))
    XCTAssertEqual(pane.limitRecordings, 1, "a second short of the sample hour")
    // The skipped look must not move the start of the hour.
    pane.send(.promptSubmitted(promptID: "reset-boundary", markers: []))
    pane.send(.turnEnded(TurnEnd(promptID: "reset-boundary")))
    failsOn(pane, window: .fiveHour, resetsAt: initialReset.addingTimeInterval(61 * 60))
    XCTAssertEqual(pane.limitRecordings, 2, "one hour since the first look")

    let near = Harness(.codexPersonal)
    near.ranOneTurn()
    near.advance(to: Harness.hitAt)
    let soon = near.now.addingTimeInterval(300)
    failsOn(near, window: .fiveHour, resetsAt: soon)
    cleanTurn(near)
    near.advance(to: soon)
    failsOn(near, window: .fiveHour, resetsAt: soon.addingTimeInterval(5 * 3600))
    XCTAssertEqual(near.limitRecordings, 2, "the first reported window already ended")
  }

  /// ⟲ F4: with no window and no reset that is one key too: an account whose token counts keep saying "reached" saves one file, not one a turn.
  func testNoWindowAndNoResetIsOneKeyToo() {
    let (pane, _) = reportingMidTurn(window: .unknown, resetsAt: nil)
    pane.send(.turnEnded(TurnEnd(turnID: "t2")))
    for turn in 0..<45 {
      pane.advance(by: 30)
      pane.send(.turnStarted(turnID: "t\(turn + 3)"))
      pane.advance(by: 1)
      pane.send(.limitReported(UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: pane.now)))
      pane.advance(by: 30)
      pane.send(.turnEnded(TurnEnd(turnID: "t\(turn + 3)")))
    }
    XCTAssertEqual(pane.limitRecordings, 1)
  }

  /// ⟲ F4: a mid-turn report that names neither, and a failure that names both: the file's key is the failure's, so that limit's next hit saves none.
  func testTheTurnsEndNamesTheFilesKey() {
    let (pane, _) = reportingMidTurn(window: .unknown, resetsAt: nil)
    pane.advance(by: 1)
    let named = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(named))))
    XCTAssertEqual(pane.limitRecordings, 1)
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1, "the same limit")
  }

  /// ⟲ F4: another window, or a reset that is really another one, is another limit, and gets its file.
  func testAnotherWindowOrResetRecordsAgain() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 1)
    cleanTurn(pane)
    failsOn(pane, window: .fiveHour, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 2, "another window")
    cleanTurn(pane)
    pane.advance(to: Harness.weeklyResetAt)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt.addingTimeInterval(LimitWatchPane.sameResetTolerance + 60))
    XCTAssertEqual(pane.limitRecordings, 3, "another reset")
    cleanTurn(pane)
    failsOn(pane, window: .weekly, resetsAt: Harness.weeklyResetAt)
    XCTAssertEqual(pane.limitRecordings, 3, "the first one again")
  }

  /// ⟲ F4: a failed turn that only names a limit: at most one file per pane per hour, and of its own kind. Its own hour has no bearing on a usage limit's file.
  func testAFailedTurnThatNamesALimitRecordsAtMostOnceAnHour() {
    let pane = Harness(.codexPersonal)
    pane.ranOneTurn()
    pane.advance(to: Harness.hitAt)
    let first = Harness.hitAt.addingTimeInterval(1)
    for turn in 0..<45 {
      pane.send(.turnStarted(turnID: "t\(turn)"))
      pane.advance(by: 1)
      pane.send(.turnFailed(TurnFailure(error: "rate_limit_exceeded", kind: .other)))
      pane.advance(by: 5)
    }
    XCTAssertEqual(pane.recordedKinds, [.otherFailure])
    pane.completeRecording(pane.recordingRequests[0], savedName: "other-visible.txt", hasRows: true)
    pane.advance(to: first.addingTimeInterval(LimitWatchPane.otherRecordingGap - 1))
    pane.send(.turnStarted(turnID: "a"))
    pane.send(.turnFailed(TurnFailure(error: "rate_limit_exceeded", kind: .other)))
    XCTAssertEqual(pane.recordedKinds, [.otherFailure], "a second short")
    pane.advance(to: first.addingTimeInterval(LimitWatchPane.otherRecordingGap))
    pane.send(.turnStarted(turnID: "b"))
    pane.send(.turnFailed(TurnFailure(error: "rate_limit_exceeded", kind: .other)))
    XCTAssertEqual(pane.recordedKinds, [.otherFailure, .otherFailure])
    pane.send(.turnStarted(turnID: "c"))
    pane.advance(by: 1)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: Harness.weeklyResetAt, observedAt: pane.now)
    pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
    XCTAssertEqual(pane.recordedKinds, [.otherFailure, .otherFailure, .usageLimit])
  }

  /// ⟲ F4: a failed turn's word that holds the letters only: nothing.
  func testAFailedTurnsWordThatOnlyHoldsTheLettersRecordsNothing() {
    for word in ["unlimited_plan_error", "delimiter_error", "ulimit"] {
      let pane = Harness(.codexPersonal)
      pane.ranOneTurn()
      pane.send(.turnStarted())
      pane.send(.turnFailed(TurnFailure(error: word, kind: .other)))
      XCTAssertEqual(pane.limitRecordings, 0, word)
    }
  }

  /// ⟲ D7: a Claude pane's limit never asks for the recorder, nor does a failed turn that names one.
  func testAClaudeLimitNeverRecords() {
    let pane = Harness(.claudePersonal)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    pane.ticks(for: 600)
    XCTAssertEqual(pane.limitRecordings, 0)
    let failed = Harness(.claudePersonal)
    failed.ranOneTurn()
    failed.send(.promptSubmitted(promptID: "p2", markers: []))
    failed.send(.turnFailed(TurnFailure(error: "rate_limit_exceeded", kind: .other)))
    XCTAssertEqual(failed.limitRecordings, 0)
  }

  /// ⟲ A failed Codex turn whose word names a limit Corc doesn't read as a usage limit: a renamed word, a rate limit. Corc still saves the screen, so it can learn it; the
  /// hold stays a failed turn's. Any other failed turn saves nothing.
  func testAFailedTurnThatNamesALimitRecords() {
    let named = Harness(.codexPersonal)
    named.ranOneTurn()
    named.send(.turnStarted())
    named.send(.turnFailed(TurnFailure(error: "usage_limit_reached_v2", kind: .other)))
    XCTAssertEqual(named.recordedKinds, [.otherFailure])
    let other = Harness(.codexPersonal)
    other.ranOneTurn()
    other.send(.turnStarted())
    other.send(.turnFailed(TurnFailure(error: "other", kind: .other)))
    XCTAssertEqual(other.limitRecordings, 0)
  }
}
