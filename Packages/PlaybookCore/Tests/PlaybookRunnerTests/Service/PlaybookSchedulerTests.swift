import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// PB3 #3 (plan §3.10, §7, A7, A8, D7): the scheduler on an injected clock — ticks, wake, the
/// 10-minute catch-up, exactly once per slot, only while holding the lock. Real `state.json` and run
/// records; a fake copy and CLI (`ServiceSteps`).
@MainActor
final class PlaybookSchedulerTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  private func tick(_ engine: PlaybookEngine, at date: Date) async {
    fixture.clock.set(date)
    await engine.tick()
    await engine.waitUntilIdle()
  }

  /// Seeds `state.json` before any engine runs (a lock taken and given back, as a quit CommandOS did).
  private func seed(_ change: (PlaybookStates) throws -> PlaybookStates) throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: fixture.folder))
    defer { lock.release() }
    try fixture.stateStore.update(holding: lock, change)
  }

  private func hash(_ schedule: String) throws -> String {
    try PlaybookParser.parse(id: "x", text: "---\nrole: Reviewer\nschedule: \(schedule)\n---\nRead the code.\n")
      .spendLinesHash
  }

  // MARK: Exactly once

  /// ⟲ Turned On before its slot: it runs once at the slot, and later ticks never run it again.
  func testATurnedOnPlaybookRunsOnceAtItsSlotAndNeverAgain() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)

    await tick(engine, at: monday7.plus(minutes: 59))
    XCTAssertEqual(fixture.runs(key).count, 0)
    for minutes in [60.5, 61.5, 62.5, 90, 119] { await tick(engine, at: monday7.plus(minutes: minutes)) }

    let runs = fixture.runs(key)
    XCTAssertEqual(runs.count, 1, "\(runs.map(\.outcome))")
    XCTAssertEqual(runs.first?.slot, monday7.plus(hours: 1))
    XCTAssertEqual(runs.first?.trigger, .scheduled)
    guard case .completed = runs.first?.outcome?.result else { return XCTFail("\(String(describing: runs.first?.outcome))") }
    XCTAssertEqual(fixture.record(key)?.watermark, monday7.plus(hours: 1))
    XCTAssertNil(fixture.record(key)?.runningRunID)
  }

  /// ⟲ Plan §7: a playbook an agent (or `git pull`) adds runs on no schedule until turned on, and
  /// turning it on never runs a past slot at once.
  func testANewPlaybookNeverRunsOnItsScheduleUntilTurnedOn() async throws {
    let project = try fixture.project("app", playbooks: ["nightly": "daily 00:01"])
    let key = fixture.key("nightly", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    XCTAssertEqual(fixture.record(key)?.mode, .off)

    let tuesday = monday7.plus(hours: 17)  // Tue 00:00
    for minutes in [0.0, 1.5, 2.5, 5] { await tick(engine, at: tuesday.plus(minutes: minutes)) }
    XCTAssertTrue(fixture.runs(key).isEmpty, "an Off playbook took its slot: \(fixture.runs(key))")

    try await engine.turnOn(key)
    await tick(engine, at: tuesday.plus(minutes: 6))
    XCTAssertTrue(fixture.runs(key).isEmpty, "Turn On ran the past 00:01 slot")

    let wednesday = tuesday.plus(hours: 24)
    await tick(engine, at: wednesday.plus(seconds: 30))
    await tick(engine, at: wednesday.plus(minutes: 1.5))
    XCTAssertEqual(fixture.runs(key).map(\.slot), [wednesday.plus(minutes: 1)])
  }

  /// ⟲ Plan §7: three missed weeks collapse to one run, 10 minutes after launch (D7) — not at launch.
  func testThreeMissedWeeksRunOnceTenMinutesAfterLaunch() async throws {
    let project = try fixture.project("app", playbooks: ["arch": "weekly mon 08:00"])
    let key = fixture.key("arch", in: project)
    let hash = try hash("weekly mon 08:00")
    let threeWeeksAgo = monday7.plus(hours: -21 * 24)
    try seed { $0.setting(PlaybookRecord.discovered.turningOn(now: threeWeeksAgo, spendHash: hash), for: key) }

    let launch = monday7.plus(hours: 26)  // Tue 09:00
    fixture.clock.set(launch)
    let engine = fixture.makeEngine()
    await engine.start()
    await engine.waitUntilIdle()
    XCTAssertTrue(fixture.runs(key).isEmpty, "a missed slot ran at launch, not after the catch-up delay")
    await tick(engine, at: launch.plus(minutes: 5))
    XCTAssertTrue(fixture.runs(key).isEmpty)

    for minutes in [10.5, 11.5, 12.5, 40] { await tick(engine, at: launch.plus(minutes: minutes)) }
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1)])
    XCTAssertEqual(fixture.requests.count, 1)
  }

  /// ⟲ D7: a slot missed while closed, with the next slot less than half a period away, is recorded
  /// as missed (a skipped run that uses the slot) and only the next slot runs.
  func testAMissedSlotCloseToTheNextIsRecordedAndOnlyTheNextRuns() async throws {
    let project = try fixture.project("app", playbooks: ["arch": "weekly mon 08:00"])
    let key = fixture.key("arch", in: project)
    let hash = try hash("weekly mon 08:00")
    try seed { $0.setting(PlaybookRecord.discovered.turningOn(now: self.monday7.plus(hours: -24 * 7), spendHash: hash), for: key) }

    let sunday8pm = monday7.plus(hours: 6 * 24 + 13)
    fixture.clock.set(sunday8pm)
    let engine = fixture.makeEngine()
    await engine.start()
    await tick(engine, at: sunday8pm.plus(minutes: 15))

    let missed = fixture.runs(key)
    XCTAssertEqual(missed.map(\.slot), [monday7.plus(hours: 1)])
    XCTAssertEqual(missed.first?.outcome?.result, .skipped(reason: PlaybookEngine.missedReason))
    XCTAssertEqual(missed.first?.isUnread, false)
    XCTAssertTrue(fixture.requests.isEmpty, "a missed slot was run")
    XCTAssertEqual(fixture.record(key)?.watermark, monday7.plus(hours: 1))

    let nextMonday = monday7.plus(hours: 7 * 24)
    await tick(engine, at: nextMonday.plus(minutes: 59))
    await tick(engine, at: nextMonday.plus(minutes: 60.5))
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1), nextMonday.plus(hours: 1)])
    XCTAssertEqual(fixture.requests.count, 1)
  }

  /// ⟲ A7: two CommandOS processes on one data folder run a slot once. The one without the lock
  /// changes nothing — and takes over (sweep first) once the holder is gone, without re-running the
  /// used slot.
  func testTwoCommandOSRunASlotOnceAndTheSecondTakesOverAfterTheFirstQuits() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let first = fixture.makeEngine()
    let second = fixture.makeEngine()
    await first.start()
    await second.start()
    XCTAssertFalse(first.snapshot.isSchedulerElsewhere)
    XCTAssertTrue(second.snapshot.isSchedulerElsewhere)
    try await first.turnOn(key)

    do {
      try await second.runNow(key)
      XCTFail("the second CommandOS started a run")
    } catch {
      XCTAssertEqual(error as? PlaybookServiceError, .schedulerElsewhere)
    }
    do {
      try await second.turnOff(key)
      XCTFail("the second CommandOS changed state")
    } catch {
      XCTAssertEqual(error as? PlaybookServiceError, .schedulerElsewhere)
    }

    for minutes in [59.0, 60.5, 61.5] {
      await tick(first, at: monday7.plus(minutes: minutes))
      await tick(second, at: monday7.plus(minutes: minutes))
    }
    XCTAssertEqual(fixture.runs(key).count, 1)

    first.lock?.release()  // the first CommandOS quit
    await tick(second, at: monday7.plus(minutes: 62.5))
    XCTAssertFalse(second.snapshot.isSchedulerElsewhere, "the second CommandOS never took over")
    await tick(second, at: monday7.plus(minutes: 63.5))
    XCTAssertEqual(fixture.runs(key).count, 1, "the used slot ran again after the take-over")
    try await second.turnOff(key)
    XCTAssertEqual(fixture.record(key)?.mode, .off)
  }

  /// Plan §7: a crash after the slot was taken never re-runs it. The launch sweep ends the run
  /// `interrupted` (a notice, D2) and the slot stays used.
  func testACrashAfterTheSlotWasTakenNeverRerunsIt() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let hash = try hash("daily 08:00")
    let slot = monday7.plus(hours: 1)
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: fixture.folder))
    let runID = try fixture.runStore.makeRun(for: key, startedAt: slot, holding: lock)
    try fixture.runStore.save(
      PlaybookRunRecord(runID: runID, playbook: key, projectFolder: project.path, trigger: .scheduled, slot: slot, startedAt: slot),
      holding: lock)
    try fixture.stateStore.update(holding: lock) { states in
      states.setting(
        PlaybookRecord.discovered.turningOn(now: self.monday7, spendHash: hash).takingSlot(slot, runID: runID, dayKey: "2026-09-28"),
        for: key)
    }
    lock.release()

    fixture.clock.set(slot.plus(minutes: 5))
    let engine = fixture.makeEngine()
    await engine.start()
    await tick(engine, at: slot.plus(minutes: 6))
    await tick(engine, at: slot.plus(minutes: 7))

    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.interrupted])
    XCTAssertTrue(fixture.requests.isEmpty)
    XCTAssertEqual(fixture.notices.count, 1)
    XCTAssertNil(fixture.record(key)?.runningRunID)
  }

  /// Pause All: no scheduled run starts and no slot is used; turning it off sets the watermark to
  /// now, so the paused-over slot never runs (A8).
  func testPauseAllRunsNothingAndOffDoesNotRunThePausedOverSlot() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    try await engine.setPauseAll(true)

    await tick(engine, at: monday7.plus(minutes: 59))
    await tick(engine, at: monday7.plus(minutes: 60.5))
    XCTAssertTrue(fixture.runs(key).isEmpty)
    XCTAssertNil(engine.snapshot.projects.first?.rows.first?.nextRun)

    try await engine.setPauseAll(false)
    await tick(engine, at: monday7.plus(minutes: 61.5))
    XCTAssertTrue(fixture.runs(key).isEmpty)
    XCTAssertEqual(engine.snapshot.projects.first?.rows.first?.nextRun, monday7.plus(hours: 25))
  }

  /// ⟲ D7: a slot that passed while the Mac slept runs 10 minutes after it woke, not at once — even
  /// when the first tick after wake comes before the wake notice (sleep shows as wall time the awake
  /// clock did not see).
  func testASlotMissedWhileAsleepWaitsTenMinutesAfterWake() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    await tick(engine, at: monday7.plus(minutes: 30))

    fixture.clock.sleep(until: monday7.plus(hours: 2))
    await tick(engine, at: monday7.plus(hours: 2))
    XCTAssertTrue(fixture.runs(key).isEmpty, "a slot missed while asleep ran at wake")
    await tick(engine, at: monday7.plus(hours: 2, minutes: 9))
    XCTAssertTrue(fixture.runs(key).isEmpty)
    await tick(engine, at: monday7.plus(hours: 2, minutes: 10.5))
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1)])
  }

  /// The wake notice alone restarts the catch-up delay too.
  func testTheWakeNoticeStartsTheCatchUpDelay() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    await tick(engine, at: monday7.plus(minutes: 30))

    fixture.clock.sleep(until: monday7.plus(hours: 3))
    await engine.didWake()
    await engine.waitUntilIdle()
    XCTAssertTrue(fixture.runs(key).isEmpty)
    await tick(engine, at: monday7.plus(hours: 3, minutes: 10.5))
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1)])
  }

  /// ⟲ QA11: a scheduled catch-up the guard skips shows the next slot as soon as the skip is
  /// recorded. The row kept "Next run today at" the catch-up time, now past, until the next tick.
  func testASkippedCatchUpShowsTheNextSlotOnceRecorded() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    await tick(engine, at: monday7.plus(minutes: 30))
    fixture.clock.sleep(until: monday7.plus(hours: 2))
    await tick(engine, at: monday7.plus(hours: 2))
    XCTAssertEqual(
      engine.snapshot.projects.first?.rows.first?.nextRun, monday7.plus(hours: 2, minutes: 10),
      "no catch-up was planned — the test is void")

    fixture.usage.isUsageOn = false
    await tick(engine, at: monday7.plus(hours: 2, minutes: 10.5))

    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.skipped(reason: SkipReason.usageOff.description)])
    XCTAssertEqual(engine.snapshot.projects.first?.rows.first?.nextRun, monday7.plus(hours: 25))
  }

  /// App Nap stretches ticks (minutes apart) on an awake Mac: a due slot still runs at once, and a
  /// catch-up still comes — the stretched gap is not mistaken for sleep.
  func testStretchedTicksOnAnAwakeMacAreNotSleep() async throws {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    await tick(engine, at: monday7.plus(minutes: 56))
    await tick(engine, at: monday7.plus(minutes: 64))
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1)])
  }
}
