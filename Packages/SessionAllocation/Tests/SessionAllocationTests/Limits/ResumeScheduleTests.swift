import XCTest
@testable import SessionAllocation

/// Plan S4 #4 (gate A2, fold A, I14): Claude resumes itself and is never typed into — CommandOS
/// watches, takes the stale path (Show Pane) when Claude goes stale or does not continue within 5 min
/// of the reset, and shows the limit screen when its setting turns out to be off. A Codex "continue"
/// comes only with `codexWritesEnabled`: after the reset plus 60–120 s, never before it whatever a
/// reading says, once per reset, never without a reset time. After a sleep, re-check first. Injected
/// clocks only.
final class ResumeScheduleTests: XCTestCase {
  private typealias F = LimitFixtures
  private let reset = F.t0 + 3_600
  private let awakeBase: TimeInterval = 10_000

  /// The clocks `offset` seconds after `t0`. The Mac was awake the whole time unless `awake` says less.
  private func clock(_ offset: TimeInterval, awake: TimeInterval? = nil) -> ResumeClock {
    ResumeClock(wall: F.t0 + offset, awake: awakeBase + (awake ?? offset))
  }

  /// The same clocks, with the Mac's last wake (`kern.waketime`) `woke` seconds after `t0`.
  private func clock(_ offset: TimeInterval, awake: TimeInterval, wokeAt woke: TimeInterval) -> ResumeClock {
    ResumeClock(wall: F.t0 + offset, awake: awakeBase + awake, lastWake: F.t0 + woke)
  }

  /// A schedule waiting on `hit` since `t0`. The default is Codex after C0b (`codexWritesEnabled`).
  private func waiting(
    hit: UsageLimitHit = F.hit(.codexPersonal), capabilities: ResumeCapabilities = F.codexTyping,
    policy: LimitPolicy = .waitAndResume, unit: Double = 0
  ) -> ResumeSchedule {
    ResumeSchedule().waiting(for: hit, capabilities: capabilities, policy: policy, jitterUnit: unit, at: clock(0))
  }


  /// One tick's step. The current capabilities default to Codex after C0b, as `waiting` does.
  private func step(
    _ schedule: ResumeSchedule, _ clock: ResumeClock, quota: LaunchQuota? = nil,
    capabilities: ResumeCapabilities = F.codexTyping
  ) -> ResumeStep {
    schedule.tick(at: clock, quota: quota, capabilities: capabilities).step
  }

  private func codexQuota(fiveHour: Double, observedAt: Date, freshness: QuotaFreshness = .exact) -> LaunchQuota {
    F.quota(.codexPersonal, fiveHour: fiveHour, freshness: freshness, observedAt: observedAt)
  }

  // MARK: Typed "continue" (Codex after C0b)

  /// ⟲ Due at the reset plus a jitter of 60–120 s, from the caller's random unit (clamped).
  func testTheTypedResumeIsDueSixtyToOneHundredTwentySecondsAfterTheReset() {
    let early = clock(3_000)
    XCTAssertEqual(step(waiting(unit: 0), early), .waitUntil(reset + 60))
    XCTAssertEqual(step(waiting(unit: 0.5), early), .waitUntil(reset + 90))
    XCTAssertEqual(step(waiting(unit: 1), early), .waitUntil(reset + 120))
    XCTAssertEqual(step(waiting(unit: -3), early), .waitUntil(reset + 60))
    XCTAssertEqual(step(waiting(unit: 7), early), .waitUntil(reset + 120))
    XCTAssertEqual(step(waiting(unit: .nan), early), .waitUntil(reset + 60))
  }

  /// ⟲ I14: never before the reset, even when a reading (stale or exact) seems to show room.
  func testNeverBeforeTheResetWhateverAReadingSays() {
    let schedule = waiting()
    let roomy = codexQuota(fiveHour: 0.05, observedAt: F.t0 + 600)
    XCTAssertEqual(step(schedule, clock(3_659), quota: roomy), .waitUntil(reset + 60))
    let stale = codexQuota(fiveHour: 0.05, observedAt: F.t0 - 600, freshness: .stale)
    XCTAssertEqual(step(schedule, clock(1_200), quota: stale), .waitUntil(reset + 60))
  }

  /// ⟲ I14: at most once per reset — the typed resume fires once, and a repeated hit for the same reset
  /// never types again.
  func testTheTypedResumeFiresOncePerReset() {
    let (afterResume, first) = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping)
    XCTAssertEqual(first, .typeContinue)
    XCTAssertEqual(step(afterResume, clock(3_700)), .idle)
    let again = afterResume.waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: clock(3_800))
    XCTAssertEqual(step(again, clock(3_900)), .resumed)
    XCTAssertEqual(step(again, clock(9_000)), .resumed)
  }

  /// ⟲ No reset time: nothing proves the window reset, so nothing is typed — banner only.
  func testNoResetTimeIsNeverTyped() {
    let schedule = waiting(hit: F.hit(.codexPersonal, resetsAt: nil))
    let roomy = codexQuota(fiveHour: 0.0, observedAt: F.t0 + 1_200)
    XCTAssertEqual(step(schedule, clock(600)), .leftToOwner)
    XCTAssertEqual(step(schedule, clock(20_000), quota: roomy), .leftToOwner)
  }

  /// ⟲ The reset passed, but an exact reading taken after it still shows the window full: wait.
  func testAWindowStillFullAfterTheResetWaitsForUsage() {
    let full = codexQuota(fiveHour: 1.0, observedAt: reset + 30)
    XCTAssertEqual(step(waiting(), clock(3_660), quota: full), .waitForUsage)
    let room = codexQuota(fiveHour: 0.0, observedAt: reset + 30)
    XCTAssertEqual(step(waiting(), clock(3_660), quota: room), .typeContinue)
  }

  /// ⟲ review-f4 B4: the hit's 5-hour window reset, but an exact reading taken after it shows the weekly
  /// window (or the session's model bucket) still full — "continue" would fail again: wait for usage.
  func testAnyWindowStillFullAfterTheResetWaitsForUsage() {
    let weeklyFull = F.quota(.codexPersonal, fiveHour: 0.0, weekly: 1.0, observedAt: reset + 30)
    XCTAssertEqual(step(waiting(), clock(3_660), quota: weeklyFull), .waitForUsage)
    let bucketHit = F.hit(.codexPersonal, window: .modelBucket("gpt-6-sol"))
    let bucketFull = F.quota(.codexPersonal, fiveHour: 0.0, weekly: 0.2, perModel: ["gpt-6-sol": 1.0], observedAt: reset + 30)
    XCTAssertEqual(step(waiting(hit: bucketHit), clock(3_660), quota: bucketFull), .waitForUsage)
    let room = F.quota(.codexPersonal, fiveHour: 0.0, weekly: 0.99, observedAt: reset + 30)
    XCTAssertEqual(step(waiting(), clock(3_660), quota: room), .typeContinue)
  }

  /// ⟲ A1/A20 default: with the shipped capabilities a Codex pane is never typed into; banner only.
  func testTheDefaultCapabilitiesNeverType() {
    var schedule = waiting(capabilities: ResumeCapabilities())
    var steps: [ResumeStep] = []
    for offset in stride(from: 0.0, through: 20_000, by: 300) {
      let (next, step) = schedule.tick(at: clock(offset), quota: nil, capabilities: ResumeCapabilities())
      steps.append(step)
      schedule = next
    }
    XCTAssertFalse(steps.contains(.typeContinue))
    XCTAssertEqual(steps.first, .waitUntil(reset))
    XCTAssertEqual(steps.last, .leftToOwner)
  }

  // MARK: Sleep

  /// ⟲ The Mac slept past the due time: re-check first, and nothing is typed until `rechecked()`.
  func testAfterASleepItRechecksFirst() {
    let (schedule, wake) = waiting().tick(at: clock(4_000, awake: 100), quota: nil, capabilities: F.codexTyping)
    XCTAssertEqual(wake, .recheckFirst)
    XCTAssertEqual(step(schedule, clock(4_010, awake: 110)), .recheckFirst)
    XCTAssertEqual(step(schedule.rechecked(), clock(4_010, awake: 110)), .typeContinue)
  }

  /// ⟲ App Nap stretches ticks on an awake Mac: a long gap with awake time running too is no sleep.
  func testAStretchedTickOnAnAwakeMacIsNoSleep() {
    XCTAssertEqual(step(waiting(), clock(4_000)), .typeContinue)
  }

  /// A clock set back is a clock change too: re-check first.
  func testAClockSetBackRechecks() {
    let (schedule, _) = waiting().tick(at: clock(600), quota: nil, capabilities: F.codexTyping)
    XCTAssertEqual(step(schedule, clock(400, awake: 700)), .recheckFirst)
  }

  /// ⟲ review-f4 N1: a sleep BETWEEN two waits is no wake of the second one, and a re-check the first
  /// still owed ends with it. Drift counts only between ticks of one wait, so the next limit's typed
  /// "continue" is not left to the owner (with usage off, a wake's reading never comes).
  func testASleepBetweenTwoWaitsIsNoWakeOfTheNext() {
    let (first, _) = waiting().tick(at: clock(600), quota: nil, capabilities: F.codexTyping)
    let (woke, _) = first.tick(at: clock(2_000, awake: 700), quota: nil, capabilities: F.codexTyping)
    XCTAssertTrue(woke.needsRecheck)
    for ended in [first.resumeSeen(), first.cleared(), woke.resumeSeen(), woke.cleared()] {
      // Eight hours asleep, then the next limit — another reset — starts a wait.
      let wake = clock(29_400, awake: 1_000)
      let nextHit = F.hit(.codexPersonal, resetsAt: F.t0 + 32_000, observedAt: wake.wall)
      let next = ended.waiting(
        for: nextHit, capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: wake)
      XCTAssertFalse(next.needsRecheck)
      XCTAssertEqual(step(next, clock(29_460, awake: 1_060)), .waitUntil(F.t0 + 32_060))
    }
  }

  /// ⟲ review-f4 N1: idle ticks (nothing waiting) around a sleep leave no wake behind for the next wait.
  func testIdleTicksAcrossASleepLeaveNoWakeBehind() {
    var schedule = ResumeSchedule()
    schedule = schedule.tick(at: clock(0), quota: nil, capabilities: F.codexTyping).schedule
    schedule = schedule.tick(at: clock(28_800, awake: 60), quota: nil, capabilities: F.codexTyping).schedule
    let at = clock(28_860, awake: 120)
    let hit = F.hit(.codexPersonal, resetsAt: F.t0 + 32_000, observedAt: at.wall)
    let next = schedule.waiting(for: hit, capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: at)
    XCTAssertEqual(step(next, clock(28_900, awake: 160)), .waitUntil(F.t0 + 32_060))
  }

  /// ⟲ A sleep between a wait's start and its first tick still counts, and so does one between two
  /// reports of the same wait (a later report merged in).
  func testASleepWithinOneWaitStillRechecks() {
    let started = waiting()
    XCTAssertEqual(step(started, clock(2_000, awake: 100)), .recheckFirst)
    let (ticked, _) = started.tick(at: clock(600), quota: nil, capabilities: F.codexTyping)
    let merged = ticked.waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0,
      at: clock(3_000, awake: 700))
    XCTAssertEqual(step(merged, clock(3_010, awake: 710)), .recheckFirst)
  }

  /// ⟲ review-cx LOW-b: a limit written just before a sleep and first read after the wake starts its
  /// wait after the wake, so no tick of that wait saw the sleep. The Mac woke after the limit was
  /// written: re-check first, as for a wait that slept through the reset. A later report of the same
  /// wait, after the re-check, owes no second one.
  func testALimitWrittenBeforeASleepAndReadAfterTheWakeRechecksFirst() {
    // The limit at t0; the Mac slept from t0 + 10 s until past the reset; the wait starts at the wake.
    let wake = clock(4_000, awake: 10, wokeAt: 4_000)
    let started = ResumeSchedule().waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: wake)
    XCTAssertEqual(step(started, clock(4_001, awake: 11, wokeAt: 4_000)), .recheckFirst)
    let rechecked = started.rechecked()
    XCTAssertEqual(step(rechecked, clock(4_001, awake: 11, wokeAt: 4_000)), .typeContinue)
    let merged = rechecked.waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0,
      at: clock(4_005, awake: 15, wokeAt: 4_000))
    XCTAssertEqual(step(merged, clock(4_006, awake: 16, wokeAt: 4_000)), .typeContinue)
  }

  /// ⟲ review-f4 N1 holds with the Mac's last wake known: a limit written after that wake owes no
  /// re-check, however long the Mac slept before it.
  func testALimitWrittenAfterTheLastWakeOwesNoRecheck() {
    let at = clock(28_860, awake: 120, wokeAt: 28_800)
    let hit = F.hit(.codexPersonal, resetsAt: F.t0 + 32_000, observedAt: at.wall)
    let next = ResumeSchedule().waiting(for: hit, capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: at)
    XCTAssertEqual(step(next, clock(28_900, awake: 160, wokeAt: 28_800)), .waitUntil(F.t0 + 32_060))
  }

  // MARK: Claude's own auto-continue

  /// ⟲ A2: Claude resumes itself. Before the reset nothing happens; after it CommandOS watches for 5 min,
  /// then takes the stale path. It never types.
  func testClaudesOwnResumeIsWatchedNeverTyped() {
    let schedule = waiting(hit: F.hit(.claudePersonal), unit: 1)
    XCTAssertEqual(step(schedule, clock(3_000)), .waitUntil(reset))
    XCTAssertEqual(step(schedule, clock(3_600)), .expectClaudeContinue(until: reset + 300))
    XCTAssertEqual(step(schedule, clock(3_899)), .expectClaudeContinue(until: reset + 300))
    XCTAssertEqual(step(schedule, clock(3_900)), .focusPane)
  }

  /// ⟲ Claude's notices decide: fired or a turn = done; stale = the stale path, never before the reset;
  /// disabled = the setting is off after all, so Claude waits at its limit screen at once.
  func testClaudesNoticesDecideThePath() {
    let schedule = waiting(hit: F.hit(.claudePersonal))
    XCTAssertEqual(step(schedule.claudeNoticed(.fired), clock(3_650)), .idle)
    XCTAssertEqual(step(schedule.resumeSeen(), clock(3_650)), .idle)
    let stale = schedule.claudeNoticed(.stale)
    XCTAssertEqual(step(stale, clock(1_000)), .waitUntil(reset))
    XCTAssertEqual(step(stale, clock(3_600)), .focusPane)
    let disabled = schedule.claudeNoticed(.disabled)
    XCTAssertEqual(disabled.pending?.owner, .limitScreen)
    XCTAssertEqual(step(disabled, clock(1_000)), .limitScreen)
    XCTAssertEqual(step(disabled, clock(9_000)), .limitScreen)
  }

  /// ⟲ Claude at its limit screen (setting known off or not offered): banner only at every tick —
  /// nothing typed, no stale path, until a resume is seen.
  func testTheLimitScreenWaitsForTheOwner() {
    var schedule = waiting(hit: F.hit(.claudePersonal), capabilities: ResumeCapabilities(claudeAutoContinue: .knownOff))
    var steps: Set<String> = []
    for offset in stride(from: 0.0, through: 20_000, by: 300) {
      let (next, step) = schedule.tick(at: clock(offset), quota: nil, capabilities: F.codexTyping)
      steps.insert("\(step)")
      schedule = next
    }
    XCTAssertEqual(steps, ["\(ResumeStep.limitScreen)"])
    XCTAssertEqual(step(schedule.resumeSeen(), clock(20_100)), .idle)
  }

  /// No reset time: Claude may still continue on its own; a stale notice takes the stale path.
  func testClaudeWithNoResetTimeWaitsForItsNotices() {
    let schedule = waiting(hit: F.hit(.claudePersonal, resetsAt: nil))
    XCTAssertEqual(step(schedule, clock(600)), .expectClaudeContinue(until: nil))
    XCTAssertEqual(step(schedule.claudeNoticed(.stale), clock(600)), .focusPane)
    XCTAssertEqual(step(schedule.claudeNoticed(.disabled), clock(600)), .limitScreen)
  }

  // MARK: Owner

  /// Banner only: the owner resumes after the reset.
  func testAnOwnerResumeIsBannerOnly() {
    let schedule = waiting(capabilities: ResumeCapabilities())
    XCTAssertEqual(step(schedule, clock(3_000)), .waitUntil(reset))
    XCTAssertEqual(step(schedule, clock(3_600)), .leftToOwner)
    XCTAssertEqual(step(schedule.resumeSeen(), clock(3_700)), .idle)
  }

  // MARK: Review fixes

  /// ⟲ F1: the owner comes from the hit's own provider — a Claude hit is never typed into, even with
  /// Codex writes on and under every policy.
  func testAClaudeHitIsNeverTypedWhateverTheCapabilities() {
    for policy in LimitPolicy.allCases {
      var schedule = waiting(hit: F.hit(.claudePersonal), capabilities: F.codexTyping, policy: policy)
      XCTAssertEqual(schedule.pending?.owner, .claudeAutoContinue, "\(policy)")
      for offset in stride(from: 0.0, through: 20_000, by: 300) {
        let (next, step) = schedule.tick(at: clock(offset), quota: nil, capabilities: F.codexTyping)
        XCTAssertNotEqual(step, .typeContinue, "\(policy) at +\(offset)")
        schedule = next
      }
    }
  }

  /// ⟲ F1: `tick` checks for itself — even an owner that says "typed" types nothing into Claude, nor into
  /// Codex without the flag.
  func testTickRefusesToTypeIntoClaudeOrWithoutTheFlag() {
    func step(_ hit: UsageLimitHit, _ capabilities: ResumeCapabilities) -> ResumeStep {
      ResumeSchedule().waiting(for: hit, owner: .typedContinue, jitterUnit: 0, at: clock(0))
        .tick(at: clock(3_660), quota: nil, capabilities: capabilities).step
    }
    XCTAssertEqual(step(F.hit(.claudePersonal), F.codexTyping), .leftToOwner)
    XCTAssertEqual(step(F.hit(.codexPersonal), ResumeCapabilities()), .leftToOwner)
    XCTAssertEqual(step(F.hit(.codexPersonal), F.codexTyping), .typeContinue)
  }

  /// ⟲ A2: `tick` reads the limit continue's own switch for itself. A wait that began with both switches on stops
  /// typing when the switch goes off, and writes on alone never type, whatever `owner` says.
  func testTickRefusesToTypeWithTheSwitchOff() {
    let writesOnly = ResumeCapabilities(codexWritesEnabled: true)
    XCTAssertEqual(step(waiting(), clock(3_660), capabilities: writesOnly), .leftToOwner)
    let owned = ResumeSchedule().waiting(for: F.hit(.codexPersonal), owner: .typedContinue, jitterUnit: 0, at: clock(0))
    XCTAssertEqual(owned.tick(at: clock(3_660), quota: nil, capabilities: writesOnly).step, .leftToOwner)
    XCTAssertEqual(owned.tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping).step, .typeContinue)
  }

  /// ⟲ With the switch off from the start the owner resumes, and the banner counts down to the reset.
  func testASwitchOffFromTheStartLeavesTheWaitToTheOwner() {
    let writesOnly = ResumeCapabilities(codexWritesEnabled: true)
    let schedule = waiting(capabilities: writesOnly)
    XCTAssertEqual(schedule.pending?.owner, .owner)
    XCTAssertEqual(step(schedule, clock(3_000), capabilities: writesOnly), .waitUntil(reset))
    XCTAssertEqual(step(schedule, clock(3_660), capabilities: writesOnly), .leftToOwner)
  }

  /// ⟲ The reset plus the wait's own jitter, or nothing with no upcoming reset (fail closed).
  func testTheContinueIsDueAtTheResetPlusItsJitter() {
    XCTAssertEqual(waiting(unit: 0.5).pending?.continueDue, reset + 90)
    let noReset = waiting(hit: F.hit(.codexPersonal, resetsAt: nil))
    XCTAssertNil(noReset.pending?.continueDue)
    XCTAssertEqual(step(noReset, clock(9_000)), .leftToOwner)
  }

  // MARK: The pane can't take it now

  /// ⟲ Due, and the pane can't take it: nothing is typed, the reset isn't used up, and the next tick that finds the
  /// pane ready types it. `isPaneReady` is never asked before the "continue" is due.
  func testADueContinueWaitsForAPaneThatCanTakeIt() {
    let due = reset + 60
    let until = due + LimitDefaults.continuePaneWait
    let schedule = waiting()
    XCTAssertEqual(schedule.tick(at: clock(3_000), quota: nil, capabilities: F.codexTyping, isPaneReady: false).step, .waitUntil(due))
    let held = schedule.tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping, isPaneReady: false)
    XCTAssertEqual(held.step, .waitForPane(until: until))
    XCTAssertNotNil(held.schedule.pending, "the reset isn't used up")
    XCTAssertTrue(held.schedule.resumed.isEmpty)
    let ready = held.schedule.tick(at: clock(3_661), quota: nil, capabilities: F.codexTyping, isPaneReady: true)
    XCTAssertEqual(ready.step, .typeContinue)
    XCTAssertEqual(ready.schedule.resumed.count, 1)
  }

  /// ⟲ It waits a bounded time from its first busy look at the due time, then the owner resumes.
  func testAPaneThatNeverTakesItGoesToTheOwner() {
    let due = F.t0 + 3_660 + LimitDefaults.continuePaneWait
    let wall = due.timeIntervalSince(F.t0)
    let first = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping, isPaneReady: false)
    XCTAssertEqual(
      first.schedule.tick(at: clock(wall - 1), quota: nil, capabilities: F.codexTyping, isPaneReady: false).step,
      .waitForPane(until: due))
    XCTAssertEqual(first.schedule.tick(at: clock(wall), quota: nil, capabilities: F.codexTyping, isPaneReady: false).step, .paneNeverReady)
  }

  /// ⟲ review-i9b LOW-A: a rewait for the same due time (the hit's window changed, its reset did not) keeps the first
  /// busy look, so the pane wait does not start over.
  func testARewaitWithTheSameDueTimeKeepsTheFirstBusyLook() {
    let due = reset + 60
    let first = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping, isPaneReady: false)
    XCTAssertEqual(first.schedule.pending?.firstDueLook, due)
    let rewaited = first.schedule.waiting(
      for: F.hit(.codexPersonal, window: .weekly), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0,
      at: clock(4_205))
    XCTAssertEqual(rewaited.pending?.continueDue, due)
    XCTAssertEqual(rewaited.pending?.firstDueLook, due, "the old first look carries over")
    let atTheEnd = clock(3_660 + LimitDefaults.continuePaneWait)
    XCTAssertEqual(
      rewaited.tick(at: atTheEnd, quota: nil, capabilities: F.codexTyping, isPaneReady: false).step, .paneNeverReady)
  }

  /// ⟲ review-i9b LOW-A, the other side: a rewait for a different due time starts a fresh pane wait.
  func testARewaitWithAnotherDueTimeStartsItsOwnPaneWait() {
    let first = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping, isPaneReady: false)
    XCTAssertNotNil(first.schedule.pending?.firstDueLook)
    let laterReset = reset + 3_600
    let rewaited = first.schedule.waiting(
      for: F.hit(.codexPersonal, resetsAt: laterReset), capabilities: F.codexTyping, policy: .waitAndResume,
      jitterUnit: 0, at: clock(3_700))
    XCTAssertNil(rewaited.pending?.firstDueLook, "a different due time owes its own first look")
    let due = laterReset + 60
    let wall = due.timeIntervalSince(F.t0)
    let held = rewaited.tick(at: clock(wall), quota: nil, capabilities: F.codexTyping, isPaneReady: false)
    XCTAssertEqual(held.step, .waitForPane(until: due + LimitDefaults.continuePaneWait))
  }

  /// ⟲ F2 (corc3): under Ask me a Codex session is never typed into, even after C0b.
  func testAskMeNeverTypesIntoCodex() {
    let schedule = waiting(policy: .ask)
    XCTAssertEqual(schedule.pending?.owner, .owner)
    XCTAssertEqual(step(schedule, clock(3_660)), .leftToOwner)
  }

  /// ⟲ F3: a reset resumed on one account does not cover the same window of another account.
  func testAResumeOnOneAccountDoesNotCoverAnother() {
    let (afterCodex, typed) = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping)
    XCTAssertEqual(typed, .typeContinue)
    let claude = afterCodex.waiting(
      for: F.hit(.claudePersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: clock(3_700))
    XCTAssertEqual(step(claude, clock(3_700)), .expectClaudeContinue(until: reset + 300))
  }

  /// ⟲ F3: a session that hands off drops its wait without marking the reset resumed.
  func testClearedDropsTheWaitWithoutMarkingItResumed() {
    let cleared = waiting().cleared()
    XCTAssertEqual(step(cleared, clock(3_000)), .idle)
    XCTAssertEqual(cleared.resumed, [])
    let again = cleared.waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: clock(3_100))
    XCTAssertEqual(step(again, clock(3_660)), .typeContinue)
  }

  /// ⟲ F5: a reset already past at the hit proves nothing — never typed, banner only.
  func testAResetAlreadyPastIsNeverTyped() {
    let schedule = waiting(hit: F.hit(.codexPersonal, resetsAt: F.t0 - 60))
    XCTAssertEqual(step(schedule, clock(0)), .leftToOwner)
    XCTAssertEqual(step(schedule, clock(20_000)), .leftToOwner)
    let claude = waiting(hit: F.hit(.claudePersonal, resetsAt: F.t0))
    XCTAssertEqual(step(claude, clock(600)), .expectClaudeContinue(until: nil))
  }

  /// ⟲ F6: a Claude notice that lands before its hit still counts — disabled → the limit screen.
  func testANoticeBeforeTheHitStillCounts() {
    let schedule = ResumeSchedule().claudeNoticed(.disabled)
      .waiting(for: F.hit(.claudePersonal), capabilities: ResumeCapabilities(), policy: .waitAndResume,
               jitterUnit: 0, at: clock(0))
    XCTAssertEqual(schedule.pending?.owner, .limitScreen)
    XCTAssertEqual(step(schedule, clock(3_700)), .limitScreen)
  }

  /// ⟲ F9: the resumed record survives a restart: kept as JSON, it still blocks a second "continue".
  func testOncePerResetSurvivesARestart() throws {
    let (afterResume, _) = waiting().tick(at: clock(3_660), quota: nil, capabilities: F.codexTyping)
    let saved = try JSONEncoder().encode(afterResume.resumed)
    let restored = ResumeSchedule(resumed: try JSONDecoder().decode([UsageWindowKey].self, from: saved))
    let again = restored.waiting(
      for: F.hit(.codexPersonal), capabilities: F.codexTyping, policy: .waitAndResume, jitterUnit: 0, at: clock(3_700))
    XCTAssertEqual(step(again, clock(3_800)), .resumed)
  }

  /// ⟲ Review N2: a disabled notice belongs to its own limit. Once that wait ends (resumed or handed
  /// off), the next Claude limit starts with Claude's own auto-continue again.
  func testAnOldDisabledNoticeDoesNotMarkTheNextLimit() {
    let disabled = waiting(hit: F.hit(.claudePersonal)).claudeNoticed(.disabled)
    XCTAssertEqual(disabled.pending?.owner, .limitScreen)
    for ended in [disabled.resumeSeen(), disabled.cleared()] {
      let next = ended.waiting(
        for: F.hit(.claudePersonal, resetsAt: F.t0 + 20_000), capabilities: ResumeCapabilities(),
        policy: .waitAndResume, jitterUnit: 0, at: clock(4_000))
      XCTAssertEqual(next.pending?.owner, .claudeAutoContinue)
    }
  }

  /// ⟲ Review N3: `tick` reads the flag as it is now — turning `codexWritesEnabled` off mid-wait stops a
  /// pending Codex "continue".
  func testTurningCodexWritesOffMidWaitStopsTheTyping() {
    let schedule = waiting()
    XCTAssertEqual(schedule.pending?.owner, .typedContinue)
    XCTAssertEqual(step(schedule, clock(3_660), capabilities: ResumeCapabilities()), .leftToOwner)
    XCTAssertEqual(step(schedule, clock(3_660), capabilities: F.codexTyping), .typeContinue)
  }

  /// Nothing waiting: idle.
  func testNothingWaitingIsIdle() {
    XCTAssertEqual(ResumeSchedule().tick(at: clock(0), quota: nil, capabilities: F.codexTyping).step, .idle)
  }
}
