import CommandOSShell
import Darwin
import Foundation
import PlaybookCore
import SessionAllocation
import XCTest

@testable import PlaybookRunner

/// PB3 #2, #4, #5, #6 (plan §3.9, §3.10, A9, D2, O2): one run at a time, Stop, the usage wiring and
/// the mid-run stop, notifications, and quit's SIGTERM → SIGKILL.
@MainActor
final class PlaybookRunQueueTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am
  private let account = ServiceFixture.account

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    // A CLI a failed test left: only the same process (pid + start time), never a stranger on its pid.
    if let identity = fixture?.started.value { QuitKill.killNow(identity) }
    XCTAssertTrue(PB2bScratch.endGroup(of: fixture?.started.value), "a fake CLI's group outlived its SIGKILLs")
    fixture?.freezeAfterAgent?.open()
    fixture?.remove()
  }

  private func tick(_ engine: PlaybookEngine, at date: Date) async {
    fixture.clock.set(date)
    await engine.tick()
  }

  /// Polls (bounded) until `condition` holds.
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

  private func onAt8(_ id: String = "security") async throws -> (PlaybookEngine, PlaybookKey) {
    let project = try fixture.project("app-\(id)", playbooks: [id: "daily 08:00"])
    let key = fixture.key(id, in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    return (engine, key)
  }

  // MARK: Usage (PB3 #4)

  /// ⟲ A scheduled decision refreshes usage first (plan §3.8): with no reading until the refresh, the
  /// run still goes ahead — it would skip ("not fresh") if the guard read before refreshing.
  func testAScheduledDecisionRefreshesUsageFirst() async throws {
    let (engine, key) = try await onAt8()
    fixture.usage.quotas = [:]
    let account = self.account
    fixture.usage.onRefresh = { $0.quotas = [account: FakeUsage.quota(account)] }

    await tick(engine, at: monday7.plus(minutes: 59))
    await tick(engine, at: monday7.plus(minutes: 60.5))
    await engine.waitUntilIdle()

    XCTAssertGreaterThanOrEqual(fixture.usage.refreshes, 1)
    let result = fixture.runs(key).first?.outcome?.result
    guard case .completed = result else { return XCTFail("\(String(describing: result))") }
  }

  /// ⟲ Usage off: the scheduled run skips with the reason and uses its slot (no retry each tick);
  /// Run Now still runs.
  func testUsageOffSkipsTheScheduledRunButRunNowRuns() async throws {
    let (engine, key) = try await onAt8()
    fixture.usage.isUsageOn = false

    for minutes in [59.0, 60.5, 61.5, 62.5] { await tick(engine, at: monday7.plus(minutes: minutes)) }
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.skipped(reason: SkipReason.usageOff.description)])
    XCTAssertEqual(fixture.record(key)?.watermark, monday7.plus(hours: 1))

    try await engine.runNow(key)
    await engine.waitUntilIdle()
    let runs = fixture.runs(key)
    XCTAssertEqual(runs.count, 2)
    XCTAssertEqual(runs.last?.trigger, .runNow)
    guard case .completed = runs.last?.outcome?.result else { return XCTFail("\(String(describing: runs.last?.outcome))") }
  }

  /// ⟲ A9: a scheduled run whose account reaches 80 % of its 5-hour window mid-run is stopped and
  /// recorded `stoppedForUsage` (which notifies, D2).
  func testAScheduledRunStopsWhenItsFiveHourWindowReaches80Percent() async throws {
    let gate = Gate()
    fixture.agent = .wait(gate, report: ServiceFixture.report(title: "x"))
    let (engine, key) = try await onAt8()
    await tick(engine, at: monday7.plus(minutes: 59))
    await tick(engine, at: monday7.plus(minutes: 60.5))
    await waitUntil("the run's account") { engine.current?.watch.account != nil }

    fixture.usage.quotas = [account: FakeUsage.quota(account, fiveHour: 0.79)]
    await tick(engine, at: monday7.plus(minutes: 61.5))
    XCTAssertNil(engine.current?.control.stopReason, "stopped below the line")
    fixture.usage.quotas = [account: FakeUsage.quota(account, fiveHour: 0.80)]
    await tick(engine, at: monday7.plus(minutes: 62.5))
    await engine.waitUntilIdle()

    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stoppedForUsage])
    XCTAssertEqual(fixture.notices.count, 1)
  }

  /// Run Now never stops for usage; with usage unreadable mid-run a scheduled run runs on (the
  /// default until Chase answers PB-b).
  func testRunNowNeverStopsForUsage() async throws {
    let gate = Gate()
    fixture.agent = .wait(gate, report: ServiceFixture.report(title: "x"))
    let (engine, key) = try await onAt8()
    try await engine.runNow(key)
    await waitUntil("the run's account") { engine.current?.watch.account != nil }
    fixture.usage.quotas = [account: FakeUsage.quota(account, fiveHour: 0.95)]
    await tick(engine, at: monday7.plus(minutes: 1))
    XCTAssertNil(engine.current?.control.stopReason)
    gate.open()
    await engine.waitUntilIdle()
    guard case .completed = fixture.runs(key).first?.outcome?.result else { return XCTFail("\(fixture.runs(key))") }
  }

  func testUnknownUsageMidRunKeepsRunningUnlessTheTunableSaysStop() {
    let off = PlaybookUsageReading(isUsageOn: false, quotas: [:])
    let none = PlaybookUsageReading(isUsageOn: true, quotas: [:])
    let high = PlaybookUsageReading(isUsageOn: true, quotas: [account: FakeUsage.quota(account, fiveHour: 0.9)])
    XCTAssertFalse(MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: off))
    XCTAssertFalse(MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: none))
    XCTAssertTrue(MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: off, stopsWhenUnknown: true))
    XCTAssertTrue(MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: none, stopsWhenUnknown: true))
    XCTAssertTrue(MidRunUsageStop.shouldStop(trigger: .scheduled, account: account, reading: high))
    XCTAssertFalse(MidRunUsageStop.shouldStop(trigger: .runNow, account: account, reading: high))
    XCTAssertFalse(MidRunUsageStop.shouldStop(trigger: .scheduled, account: nil, reading: high))
  }

  // MARK: Queue and Stop (PB3 #2)

  /// ⟲ One run at a time: a second Run Now waits; the same playbook is never queued twice; Stop drops
  /// a waiting run (it never runs) and ends the running one (`stopped`).
  func testOneRunAtATimeNoDoubleQueueAndStop() async throws {
    let gate = Gate()
    fixture.agent = .wait(gate, report: ServiceFixture.report(title: "x"))
    let first = try fixture.project("one", playbooks: ["a": "manual"])
    let second = try fixture.project("two", playbooks: ["b": "manual"])
    let a = fixture.key("a", in: first)
    let b = fixture.key("b", in: second)
    let engine = fixture.makeEngine()
    await engine.start()

    try await engine.runNow(a)
    try await engine.runNow(b)
    XCTAssertEqual(engine.current?.key, a)
    XCTAssertEqual(engine.queue.map(\.key), [b])
    XCTAssertEqual(engine.snapshot.projects.flatMap(\.rows).first { $0.key == b }?.isQueued, true)
    for key in [a, b] {
      do {
        try await engine.runNow(key)
        XCTFail("queued twice")
      } catch {
        XCTAssertEqual(error as? PlaybookServiceError, .alreadyQueued)
      }
    }

    try await engine.stop(b)
    XCTAssertTrue(engine.queue.isEmpty)
    try await engine.stop(a)
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.runs(a).map(\.outcome?.result), [.stopped])
    XCTAssertTrue(fixture.runs(b).isEmpty, "a dropped run ran")
    XCTAssertEqual(fixture.requests.map(\.key), [a])
    XCTAssertTrue(fixture.notices.isEmpty, "a stop by Chase notified")
  }

  /// ⟲ Stop ends the CLI's process group (a real child) and records `stopped`; nothing is left.
  func testStopEndsTheProcessAndRecordsStopped() async throws {
    fixture.agent = .process(script: "exec sleep 30")
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.runNow(key)
    await waitUntil("the CLI") { fixture.started.value != nil }
    let pid = try XCTUnwrap(fixture.started.value?.pid)

    try await engine.stop(key)
    await engine.waitUntilIdle()
    XCTAssertTrue(PB2bScratch.waitUntilGone(pid, seconds: 3), "the CLI outlived Stop")
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stopped])
  }

  // MARK: Quit (PB3 #6, O2)

  /// ⟲ Quit: SIGTERM first; a CLI that ignores it is SIGKILLed 0.5 s after `beginQuit`, inside the
  /// ~1.5 s bound. `run.json` says quit stopped it, so the next launch's sweep ends it `stopped` — not
  /// `interrupted`, which would count toward the self-pause. (The run stalls after its CLI, as when
  /// CommandOS exits right after `finishQuit`.)
  func testQuitKillsACLIThatIgnoresSigtermAfterTheGraceAndTheNextLaunchRecordsStopped() async throws {
    let exited = Gate()
    fixture.freezeAfterAgent = exited
    // The pid is on record at spawn, before `sh` runs `trap`. The script marks itself ready after the
    // trap, and the test signals only then — else a loaded Mac delivers SIGTERM first and the CLI dies.
    let ready = "/private/tmp/commandos-quit-ready-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: ready) }
    fixture.agent = .process(script: "trap '' TERM; : > '\(ready)'; sleep 30 & wait; sleep 30")
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.runNow(key)
    await waitUntil("the CLI on record") { self.processOnRecord(key) != nil }
    await waitUntil("the CLI to ignore SIGTERM (its trap is set)") { FileManager.default.fileExists(atPath: ready) }
    let pid = try XCTUnwrap(processOnRecord(key)?.pid)
    let runID = try XCTUnwrap(fixture.record(key)?.runningRunID)

    let began = ProcessInfo.processInfo.systemUptime
    engine.beginQuit()
    engine.finishQuit()
    let took = ProcessInfo.processInfo.systemUptime - began

    XCTAssertGreaterThanOrEqual(took, PlaybookServiceTunables.quitGrace - 0.05)
    XCTAssertLessThan(took, 1.5)
    XCTAssertTrue(PB2bScratch.waitUntilGone(pid, seconds: 1), "the CLI survived quit")
    XCTAssertEqual(try fixture.runStore.record(for: key, runID: runID)?.stopRequest, .quit)
    XCTAssertNil(try fixture.runStore.record(for: key, runID: runID)?.outcome)

    // The next launch: this CommandOS is gone, and its lock with it.
    engine.lock?.release()
    let next = fixture.makeEngine()
    await next.start()
    XCTAssertEqual(fixture.runs(key).map(\.outcome?.result), [.stopped])
    XCTAssertEqual(fixture.record(key)?.failuresInARow, 0)
    XCTAssertNil(fixture.record(key)?.runningRunID)
    exited.open()
    await engine.waitUntilIdle()
  }

  /// A CLI that ends on SIGTERM ends quit early: no waiting out the grace.
  func testQuitReturnsEarlyWhenTheCLIEndsOnSigterm() async throws {
    fixture.agent = .process(script: "exec sleep 30")
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.runNow(key)
    await waitUntil("the CLI on record") { self.processOnRecord(key) != nil }
    let pid = try XCTUnwrap(processOnRecord(key)?.pid)

    let began = ProcessInfo.processInfo.systemUptime
    engine.beginQuit()
    engine.finishQuit()
    XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, PlaybookServiceTunables.quitGrace)
    XCTAssertTrue(PB2bScratch.waitUntilGone(pid, seconds: 1))
    await engine.waitUntilIdle()
  }

  /// The CLI the run in flight recorded at spawn.
  private func processOnRecord(_ key: PlaybookKey) -> ProcessStartIdentity? {
    guard let runID = fixture.record(key)?.runningRunID, let record = try? fixture.runStore.record(for: key, runID: runID)
    else { return nil }
    return record.process
  }

  // MARK: Notifications (PB3 #5, D2)

  /// ⟲ D2: a run with a new finding notifies, naming its run; the next run that finds only the same
  /// (still open) finding is quiet and posts nothing.
  func testANewFindingNotifiesAndAQuietRunDoesNot() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()

    fixture.agent = .report(ServiceFixture.report(title: "Unbounded cache"))
    try await engine.runNow(key)
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.notices.count, 1)
    let notice = try XCTUnwrap(fixture.notices.first)
    XCTAssertEqual(notice.title, "a: 1 new · 1 open")
    let run = try XCTUnwrap(fixture.runs(key).first)
    XCTAssertEqual(PlaybookNoticeID.parse(notice.identifier)?.key, key)
    XCTAssertEqual(PlaybookNoticeID.parse(notice.identifier)?.runID, run.runID)
    XCTAssertTrue(engine.snapshot.hasUnread)

    fixture.agent = .report(ServiceFixture.report(title: "Unbounded cache", id: "F-1"))
    try await engine.runNow(key)
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.notices.count, 1, "a quiet run notified: \(fixture.notices)")

    try await engine.markRead(key, runID: run.runID)
    XCTAssertFalse(engine.snapshot.hasUnread)
  }

  func testNoticeIDsReadOnlyWhatTheyWrote() {
    let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "App", id: "security")
    let id = PlaybookNoticeID.make(key: key, runID: "2026-09-28-080000-ab12")
    XCTAssertEqual(PlaybookNoticeID.parse(id)?.key, key)
    XCTAssertEqual(PlaybookNoticeID.parse(id)?.runID, "2026-09-28-080000-ab12")
    XCTAssertNil(PlaybookNoticeID.parse("agent-notice-1"))
    XCTAssertNil(PlaybookNoticeID.parse(PlaybookNoticeID.make(key: key, runID: "../../etc")))
    XCTAssertNil(PlaybookNoticeID.parse(PlaybookNoticeID.prefix + "not base64"))
  }
}
