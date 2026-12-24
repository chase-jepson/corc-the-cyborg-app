import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import XCTest

@testable import PlaybookRunner

/// review-pb3 fixes: Stop on a queued scheduled run uses its slot (HIGH-1); a project back in the scan
/// treats a past slot as missed (MED-1); "unknown usage" mid-run (L1); Stop while a run gets ready
/// (L2); quit's stop survives later saves and quit while getting ready (L3).
@MainActor
final class PlaybookReviewFixTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am
  private let account = ServiceFixture.account

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.freezeAtUnlock?.open()
    fixture?.usage.refreshGate?.open()
    fixture?.remove()
  }

  private func tick(_ engine: PlaybookEngine, at date: Date) async {
    fixture.clock.set(date)
    await engine.tick()
  }

  private func waitUntil(
    _ what: String, seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
      guard Date() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  // MARK: HIGH-1

  /// ⟲ Stop on a scheduled run waiting behind a Run Now uses its slot, quietly: the next tick does not
  /// queue it again, it never runs, and nothing notifies or counts as a failure.
  func testStopOnAQueuedScheduledRunUsesItsSlotAndItNeverComesBack() async throws {
    let gate = Gate()
    fixture.agent = .wait(gate, report: ServiceFixture.report(title: "x"))
    let manual = try fixture.project("one", playbooks: ["a": "manual"])
    let scheduled = try fixture.project("two", playbooks: ["b": "daily 08:00"])
    let a = fixture.key("a", in: manual)
    let b = fixture.key("b", in: scheduled)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(b)

    fixture.clock.set(monday7.plus(minutes: 59))
    try await engine.runNow(a)
    await tick(engine, at: monday7.plus(minutes: 60.5))
    XCTAssertEqual(engine.queue.map(\.key), [b])

    try await engine.stop(b)
    await tick(engine, at: monday7.plus(minutes: 61.5))
    XCTAssertTrue(engine.queue.isEmpty, "the stopped scheduled run came back")
    gate.open()
    await engine.waitUntilIdle()
    await tick(engine, at: monday7.plus(minutes: 62.5))
    await engine.waitUntilIdle()

    XCTAssertEqual(fixture.requests.map(\.key), [a], "the run Chase stopped ran anyway")
    let runs = fixture.runs(b)
    XCTAssertEqual(runs.map(\.outcome?.result), [.skipped(reason: PlaybookEngine.stoppedBeforeStartReason)])
    XCTAssertEqual(runs.first?.slot, monday7.plus(hours: 1))
    XCTAssertEqual(runs.first?.isUnread, false)
    XCTAssertEqual(fixture.record(b)?.watermark, monday7.plus(hours: 1))
    XCTAssertEqual(fixture.record(b)?.failuresInARow, 0)
  }

  // MARK: MED-1

  /// ⟲ D7 for a project that comes back into the scan while CommandOS stays open (dropped from
  /// recents, a drive unmounted): six days later, hours before the next slot, the missed slot is
  /// recorded as missed — it does not run at once — and the next slot runs.
  func testAProjectBackInTheScanTreatsAPastSlotAsMissed() async throws {
    let project = try fixture.project("app", playbooks: ["arch": "weekly mon 08:00"])
    let key = fixture.key("arch", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    await tick(engine, at: monday7.plus(minutes: 30))

    fixture.recents = []
    await engine.scanNow()
    for hours in stride(from: 1.0, through: 6 * 24 + 13, by: 6) { await tick(engine, at: monday7.plus(hours: hours)) }
    XCTAssertTrue(fixture.runs(key).isEmpty)

    let sunday8pm = monday7.plus(hours: 6 * 24 + 13)
    fixture.recents = [project]
    await engine.scanNow()
    await tick(engine, at: sunday8pm.plus(minutes: 1))
    await engine.waitUntilIdle()
    XCTAssertTrue(fixture.requests.isEmpty, "a six-day-old slot ran the moment the project came back")
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.skipped(reason: PlaybookEngine.missedReason)])

    let nextMonday = monday7.plus(hours: 7 * 24)
    for minutes in stride(from: 0.0, through: 61, by: 1.5) { await tick(engine, at: nextMonday.plus(minutes: minutes)) }
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.requests.count, 1)
  }

  /// A project back the day after its slot catches up 10 minutes after it came back, not at once.
  func testAProjectBackTheNextDayCatchesUpTenMinutesLater() async throws {
    let project = try fixture.project("app", playbooks: ["arch": "weekly mon 08:00"])
    let key = fixture.key("arch", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    fixture.recents = []
    await engine.scanNow()
    await tick(engine, at: monday7.plus(hours: 26))

    let back = monday7.plus(hours: 26, minutes: 1)
    fixture.clock.set(back)
    fixture.recents = [project]
    await engine.scanNow()
    await tick(engine, at: back.plus(minutes: 1))
    await engine.waitUntilIdle()
    XCTAssertTrue(fixture.requests.isEmpty)
    await tick(engine, at: back.plus(minutes: 10.5))
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.runs(key).map(\.slot), [monday7.plus(hours: 1)])
  }

  // MARK: L1

  /// ⟲ "Unknown usage" means off, no reading, a stale or unknown reading, or a broken number — never
  /// "this account has no 5-hour window". With the tunable off, none of them stops a run.
  func testUnknownUsageIsNotAnAccountWithoutAFiveHourWindow() {
    let weeklyOnly = LaunchQuota(
      facts: QuotaFacts(
        subscription: account, fiveHourFraction: 0, weeklyFraction: 0.2, perModelFraction: [:], freshness: .exact),
      hasFiveHourWindow: false, hasWeeklyWindow: true)
    let stale = LaunchQuota(
      facts: QuotaFacts(
        subscription: account, fiveHourFraction: 0.2, weeklyFraction: 0.2, perModelFraction: [:], freshness: .stale),
      hasFiveHourWindow: true, hasWeeklyWindow: true)
    let broken = LaunchQuota(
      facts: QuotaFacts(
        subscription: account, fiveHourFraction: .nan, weeklyFraction: 0.2, perModelFraction: [:], freshness: .exact),
      hasFiveHourWindow: true, hasWeeklyWindow: true)
    let readings: [(String, PlaybookUsageReading, Bool)] = [
      ("weekly-only exact", PlaybookUsageReading(isUsageOn: true, quotas: [account: weeklyOnly]), false),
      ("fresh 20 %", PlaybookUsageReading(isUsageOn: true, quotas: [account: FakeUsage.quota(account, fiveHour: 0.2)]), false),
      ("stale", PlaybookUsageReading(isUsageOn: true, quotas: [account: stale]), true),
      ("broken", PlaybookUsageReading(isUsageOn: true, quotas: [account: broken]), true),
      ("no reading", PlaybookUsageReading(isUsageOn: true, quotas: [:]), true),
      ("usage off", PlaybookUsageReading(isUsageOn: false, quotas: [account: weeklyOnly]), true),
    ]
    for (name, reading, isUnknown) in readings {
      XCTAssertEqual(
        MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: reading, stopsWhenUnknown: true),
        isUnknown, "tunable on: \(name)")
      XCTAssertFalse(
        MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: reading, stopsWhenUnknown: false),
        "tunable off: \(name)")
    }
  }

  // MARK: L2

  /// ⟲ Stop pressed while a scheduled run refreshes usage: it ends `stopped` before it takes its slot
  /// or makes a copy — quiet, no failure — and its slot is used (no re-run at the next tick).
  func testStopWhileAScheduledRunGetsReadyEndsItBeforeACopy() async throws {
    let (engine, key) = try await scheduledRunWaitingOnUsage()

    try await engine.stop(key)
    fixture.usage.refreshGate?.open()
    await engine.waitUntilIdle()
    await tick(engine, at: monday7.plus(minutes: 62))
    await engine.waitUntilIdle()

    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stopped])
    XCTAssertEqual(fixture.runs(key).first?.stopRequest, .byOwner)
    XCTAssertFalse(fixture.events.all.contains("createCopy"), "a copy was made after Stop")
    XCTAssertTrue(fixture.notices.isEmpty)
    XCTAssertEqual(fixture.record(key)?.failuresInARow, 0)
    XCTAssertEqual(fixture.record(key)?.watermark, monday7.plus(hours: 1))
    XCTAssertEqual(fixture.requests.count, 1)
  }

  /// A scheduled run at its slot, held in the guard's usage refresh.
  private func scheduledRunWaitingOnUsage() async throws -> (PlaybookEngine, PlaybookKey) {
    let project = try fixture.project("app", playbooks: ["security": "daily 08:00"])
    let key = fixture.key("security", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    fixture.usage.refreshGate = Gate()
    await tick(engine, at: monday7.plus(minutes: 59))
    await tick(engine, at: monday7.plus(minutes: 60.5))
    await waitUntil("the usage refresh") { fixture.usage.refreshes >= 1 }
    XCTAssertEqual(engine.current?.key, key)
    return (engine, key)
  }

  // MARK: L3

  /// ⟲ Quit while a run gets ready: it never marks itself running or makes a copy after quit, and it
  /// is recorded `stopped` (quit), not left for the sweep to call `interrupted`.
  func testQuitWhileARunGetsReadyNeverStartsIt() async throws {
    let (engine, key) = try await scheduledRunWaitingOnUsage()

    engine.beginQuit()
    engine.finishQuit()
    fixture.usage.refreshGate?.open()
    await engine.waitUntilIdle()

    XCTAssertFalse(fixture.events.all.contains("createCopy"), "the run went on after quit")
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stopped])
    XCTAssertEqual(fixture.runs(key).first?.stopRequest, .quit)
    XCTAssertNil(fixture.record(key)?.runningRunID)
  }

  /// ⟲ Quit after the CLI ended, while the run finishes its steps: a later save must not drop the
  /// quit's stop from `run.json`. CommandOS exits right after that save; the next launch's sweep
  /// ends the run `stopped`, not `interrupted` (a failure that notifies).
  func testQuitsStopSurvivesALaterSaveAndTheNextLaunchRecordsStopped() async throws {
    let held = Gate()
    fixture.freezeAtUnlock = held
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.runNow(key)
    await waitUntil("the run at its copy's unlock") {
      guard let runID = fixture.record(key)?.runningRunID, let record = try? fixture.runStore.record(for: key, runID: runID)
      else { return false }
      return record.process != nil
    }
    let runID = try XCTUnwrap(fixture.record(key)?.runningRunID)
    try await Task.sleep(for: .milliseconds(100))

    engine.beginQuit()
    engine.finishQuit()
    XCTAssertEqual(try fixture.runStore.record(for: key, runID: runID)?.stopRequest, .quit)
    fixture.exitAfterNextSave.set(true)
    held.open()
    await engine.waitUntilIdle()

    XCTAssertEqual(try fixture.runStore.record(for: key, runID: runID)?.stopRequest, .quit, "a later save dropped it")
    let next = fixture.makeEngine()
    await next.start()
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stopped])
    XCTAssertEqual(fixture.record(key)?.failuresInARow, 0)
    XCTAssertTrue(fixture.notices.isEmpty, "the quit run notified")
  }
}
