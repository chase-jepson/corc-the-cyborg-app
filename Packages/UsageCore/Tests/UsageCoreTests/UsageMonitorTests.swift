import Foundation
import SessionAllocation
import XCTest
@testable import UsageCore

/// S2.3 — the live usage engine: opt-in, "Turn usage off", one poll loop per account, Refresh now,
/// wake from sleep. A scripted runner stands in for the CLIs, so every test counts real spawns.
@MainActor
final class UsageMonitorTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)
  private var clock: TestClock!
  private var runner: ScriptedRunner!
  private var defaults: UserDefaults!
  private var suite: TestDefaults?
  /// Every monitor a test made; tearDown stops them all, so no poll loop outlives its test.
  private var monitors: [UsageMonitor] = []
  /// Alert consumers; tearDown cancels them.
  private var consumers: [Task<Void, Never>] = []

  override func setUp() async throws {
    clock = TestClock(t0)
    runner = ScriptedRunner(stdout: try Fixture.streamLine("codex/rate-limits-read-pro.json"))
    suite = try TestDefaults("UsageMonitorTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    consumers.forEach { $0.cancel() }
    consumers = []
    monitors.forEach { $0.stop() }
    monitors = []
    suite?.remove()
  }

  private func codexProbe(
    _ subscription: Subscription = .codexPersonal, exists: Bool = true
  ) -> UsageAccountProbe {
    UsageAccountProbe.codex(
      subscription: subscription, executablePath: "/private/tmp/usage-tests/codex",
      codexHome: "/private/tmp/usage-tests/codex-home", baseEnvironment: [:],
      workingDirectory: URL(fileURLWithPath: "/private/tmp"), directoryExists: { _ in exists })
  }

  /// Always reads 80 % of the weekly window (same window): one 75 % crossing, then nothing new.
  private func hotProbe() -> UsageAccountProbe {
    let resets = t0.addingTimeInterval(3 * 86_400)
    return UsageAccountProbe(
      subscription: .claudePersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/claude"), arguments: [], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, observedAt in
        .reading(
          UsageReading(
            plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 80, resetsAt: resets),
            observedAt: observedAt, source: .live))
      })
  }

  /// A consumer that logs every alert its own subscription receives, until cancelled.
  private func subscribe(_ monitor: UsageMonitor) -> (log: AlertLog, consumer: Task<Void, Never>) {
    let log = AlertLog()
    let alerts = monitor.makeThresholdAlerts()
    let consumer = Task { @MainActor in
      for await alert in alerts { log.alerts.append(alert) }
    }
    consumers.append(consumer)
    return (log, consumer)
  }

  /// A real `/bin/sh` that never answers.
  private func hungProbe(timeout: TimeInterval, sleeping seconds: Int = 30) -> UsageAccountProbe {
    UsageAccountProbe(
      subscription: .codexPersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep \(seconds)"], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: timeout,
          isAnswered: { _ in false })
      },
      parse: { stdout, observedAt in CodexUsageParser.parse(stdout: stdout, observedAt: observedAt) })
  }

  private func monitor(
    _ probes: [UsageAccountProbe]? = nil, poll: PollPolicy = PollPolicy(), freshness: FreshnessPolicy? = nil
  ) -> UsageMonitor {
    let monitor = UsageMonitor(
      probes: probes ?? [codexProbe()], runner: runner, optIn: UsageOptIn(defaults: defaults),
      pollPolicy: poll, freshnessPolicy: freshness, clock: clock.usageClock)
    monitors.append(monitor)
    return monitor
  }

  // MARK: Policy

  /// ⟲ The monitor exposes the freshness policy it classifies with, so the sidebar's "as of" follows
  /// the same one and the two cannot drift: a given policy is kept; the default follows the poll.
  func testExposesTheFreshnessPolicyItClassifiesWith() {
    let custom = FreshnessPolicy(pollInterval: 120, snapshotTTL: 30, unavailableAfter: 900)
    XCTAssertEqual(monitor(freshness: custom).freshnessPolicy, custom)
    XCTAssertEqual(monitor(poll: PollPolicy(baseInterval: 180)).freshnessPolicy, FreshnessPolicy(pollInterval: 180))
  }

  // MARK: Opt-in

  /// ⟲ Q2: a fresh install is OFF, and while off nothing — start, step, refresh, wake — spawns.
  func testOffByDefaultRunsNoProbe() async {
    let monitor = monitor()
    XCTAssertFalse(monitor.isEnabled)
    monitor.start()
    let step = await monitor.step(.codexPersonal)
    await monitor.refresh()
    monitor.didWake()
    XCTAssertNil(step)
    XCTAssertEqual(runner.runCount, 0)
    XCTAssertEqual(monitor.account(for: .codexPersonal)?.state, .off)
    XCTAssertEqual(monitor.quotaFacts[.codexPersonal]?.facts.freshness, .unknown)
  }

  /// "Show usage" is remembered, and the first poll runs at once.
  func testEnablingPersistsAndPolls() async {
    let monitor = monitor()
    monitor.setEnabled(true)
    XCTAssertTrue(UsageOptIn(defaults: defaults).isEnabled)
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1)
    guard case .fresh(let reading) = monitor.account(for: .codexPersonal)?.state else {
      return XCTFail("expected fresh, got \(String(describing: monitor.account(for: .codexPersonal)))")
    }
    XCTAssertEqual(reading.plan, "pro")
    XCTAssertEqual(monitor.quotaFacts[.codexPersonal]?.facts.freshness, .exact)
    XCTAssertEqual(monitor.quotaFacts[.codexPersonal]?.hasFiveHourWindow, false)
    // The next pass waits for the base interval instead of polling again.
    let delay = await monitor.step(.codexPersonal)
    XCTAssertEqual(delay, UsageMonitor.maxLoopSleep)
    XCTAssertEqual(runner.runCount, 1)
  }

  /// ⟲ A8: "Turn usage off" stops polling and hides the numbers at once.
  func testTurningOffStopsPollingAndHidesNumbers() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1)

    monitor.setEnabled(false)
    clock.advance(3_600)
    let step = await monitor.step(.codexPersonal)
    await monitor.refresh()
    monitor.didWake()
    XCTAssertNil(step)
    XCTAssertEqual(runner.runCount, 1)
    XCTAssertEqual(monitor.account(for: .codexPersonal)?.state, .off)
    XCTAssertNil(monitor.account(for: .codexPersonal)?.state.displayableReading)
    XCTAssertFalse(UsageOptIn(defaults: defaults).isEnabled)
  }

  /// ⟲ A probe that was running when usage went off cannot publish afterwards — not even after
  /// usage comes straight back on.
  func testProbeFromBeforeAnOffOnSwitchIsDropped() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.hold()
    let monitor = monitor()
    let pass = Task { await monitor.step(.codexPersonal) }
    await runner.waitForRuns(1)
    monitor.setEnabled(false)
    monitor.setEnabled(true)
    runner.release()
    _ = await pass.value
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: FreshnessClassifier.noReadingReason))
  }

  /// ⟲ At most one probe per account, even across an off/on switch: the new probe waits for the old.
  func testNewProbeWaitsForOneStartedBeforeAnOffOnSwitch() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.hold()
    let monitor = monitor()
    let oldPass = Task { await monitor.step(.codexPersonal) }
    await runner.waitForRuns(1)
    monitor.setEnabled(false)
    monitor.setEnabled(true)
    let newPass = Task { await monitor.step(.codexPersonal) }
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(runner.runCount, 1, "a second probe ran while the first was still running")
    runner.release()
    _ = await oldPass.value
    await runner.waitForRuns(2)
    runner.release()
    _ = await newPass.value
    guard case .fresh = monitor.account(for: .codexPersonal)?.state else {
      return XCTFail("expected fresh, got \(String(describing: monitor.account(for: .codexPersonal)?.state))")
    }
  }

  /// ⟲ Review #1: on (probe P1 running) → off → on (P2 queues behind P1) → off. When P1 ends, P2
  /// must not start a CLI: off means off.
  func testProbeQueuedBehindARunningOneNeverStartsAfterUsageGoesOff() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.hold()
    let monitor = monitor()
    monitor.start()
    await runner.waitForRuns(1)
    monitor.setEnabled(false)
    monitor.setEnabled(true)
    await waitUntil("the new loop queues a probe behind the running one") {
      monitor.account(for: .codexPersonal)?.isRefreshing == true
    }
    let queued = monitor.probeTask(for: .codexPersonal)
    monitor.setEnabled(false)
    runner.release()
    await queued?.value
    XCTAssertEqual(runner.runCount, 1, "a probe queued before usage went off still ran")
  }

  /// ⟲ Review #5 (A7): off → on keeps a timeout's backoff and its reason — the account is not
  /// respawned at once.
  func testTurningUsageOffAndOnKeepsATimeoutBackoff() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.result = ProbeRunResult(stdout: Data(), stderr: "", exitStatus: 15, timedOut: true, processID: 1)
    let monitor = monitor()
    _ = await monitor.step(.codexPersonal)
    monitor.setEnabled(false)
    monitor.setEnabled(true)
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1, "off → on respawned a probe that just timed out")
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: UsageFailure.timedOut.shortReason))
  }

  /// ⟲ Review #6: "Turn usage off" stops a hung CLI at once (its process group is killed) instead of
  /// leaving it to its 10 s timeout. Fails at a 3 s deadline, not at the probe timeout.
  func testTurningUsageOffStopsAHungProbeAtOnce() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = UsageMonitor(
      probes: [hungProbe(timeout: 10, sleeping: 10)], runner: ProcessProbeRunner(killGrace: 0.3),
      optIn: UsageOptIn(defaults: defaults), clock: clock.usageClock)
    monitors.append(monitor)
    let finished = FinishedFlag()
    Task { @MainActor in
      await monitor.refresh()
      finished.isSet = true
    }
    await waitUntil("the probe runs") { monitor.account(for: .codexPersonal)?.isRefreshing == true }
    try? await Task.sleep(for: .milliseconds(300))
    monitor.setEnabled(false)
    await waitUntil("turning usage off stops the hung probe", timeout: .seconds(3)) { finished.isSet }
  }

  /// Quit calls `stop()`: a probe running then must be stopped too (its process group killed), not
  /// left to its 10 s timeout after the app is gone. Fails at a 3 s deadline, not at the probe timeout.
  func testStopEndsARunningProbeAtOnce() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = UsageMonitor(
      probes: [hungProbe(timeout: 10, sleeping: 10)], runner: ProcessProbeRunner(killGrace: 0.3),
      optIn: UsageOptIn(defaults: defaults), clock: clock.usageClock)
    monitors.append(monitor)
    let finished = FinishedFlag()
    Task { @MainActor in
      await monitor.refresh()
      finished.isSet = true
    }
    await waitUntil("the probe runs") { monitor.account(for: .codexPersonal)?.isRefreshing == true }
    try? await Task.sleep(for: .milliseconds(300))
    monitor.stop()
    await waitUntil("stop ends the running probe", timeout: .seconds(3)) { finished.isSet }
  }

  // MARK: One in flight

  /// ⟲ A7: Refresh during a running probe joins it — nothing new spawns.
  func testRefreshJoinsTheRunningProbe() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.hold()
    let monitor = monitor()
    let pass = Task { await monitor.step(.codexPersonal) }
    await runner.waitForRuns(1)
    XCTAssertEqual(monitor.account(for: .codexPersonal)?.isRefreshing, true)
    let refresh = Task { await monitor.refresh() }
    await Task.yield()
    runner.release()
    await refresh.value
    _ = await pass.value
    XCTAssertEqual(runner.runCount, 1)
    XCTAssertEqual(monitor.account(for: .codexPersonal)?.isRefreshing, false)
  }

  /// ⟲ Refresh taps are debounced: five in ten seconds spawn one probe.
  func testRefreshBurstIsDebounced() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    for _ in 0..<5 {
      await monitor.refresh()
      clock.advance(2)
    }
    XCTAssertEqual(runner.runCount, 1)
  }

  // MARK: Failures

  /// ⟲ A4: a config folder that does not exist is never probed.
  func testMissingConfigDirIsNeverProbed() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([codexProbe(exists: false)])
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 0)
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state,
      .unavailable(reason: UsageFailure.configDirMissing.shortReason))
  }

  /// ⟲ A7: a timeout (maybe a hidden Keychain prompt) shows unavailable and backs off — the loop
  /// does not respawn right away.
  func testTimeoutShowsUnavailableAndBacksOff() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.result = ProbeRunResult(stdout: Data(), stderr: "", exitStatus: 15, timedOut: true, processID: 1)
    let monitor = monitor()
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: UsageFailure.timedOut.shortReason))
    XCTAssertEqual(monitor.schedule(for: .codexPersonal)?.consecutiveFailures, 1)
    clock.advance(60)
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1)
  }

  /// ⟲ Plan §7 "hung CLI": a real process that never answers is killed at the probe timeout, and the
  /// store shows unavailable — the Refresh returns in about a second, not after the child's 30 s.
  func testHungCLIIsKilledAtItsTimeoutAndShowsUnavailable() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = UsageMonitor(
      probes: [hungProbe(timeout: 0.5)], runner: ProcessProbeRunner(exitGrace: 0.2, killGrace: 0.2),
      optIn: UsageOptIn(defaults: defaults), clock: clock.usageClock)
    monitors.append(monitor)
    let started = ContinuousClock.now
    await monitor.refresh()
    XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), "the hung probe was not stopped at its timeout")
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: UsageFailure.timedOut.shortReason))
  }

  /// ⟲ A CLI that could not start is a failure, not an empty reading.
  func testLaunchFailureShowsUnavailable() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    runner.result = ProbeRunResult(stdout: Data(), stderr: "", exitStatus: nil, timedOut: false, processID: 0)
    let monitor = monitor()
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: UsageFailure.launchFailed.shortReason))
  }

  // MARK: Ageing and wake

  /// ⟲ Stale is never current: a waiting pass reclassifies a reading that has aged, with no poll.
  func testReadingAgesToStaleOnTheLoop() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    // Fresh for 2 × 60 s + 60 s; the base poll stays at 300 s, so the pass below only waits.
    let monitor = monitor(freshness: FreshnessPolicy(pollInterval: 60))
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(monitor.quotaFacts[.codexPersonal]?.facts.freshness, .exact)
    clock.advance(200)
    _ = await monitor.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1)
    guard case .stale = monitor.account(for: .codexPersonal)?.state else {
      return XCTFail("expected stale, got \(String(describing: monitor.account(for: .codexPersonal)?.state))")
    }
    XCTAssertEqual(monitor.quotaFacts[.codexPersonal]?.facts.freshness, .stale)
  }

  /// ⟲ A7: on wake the state is reclassified BEFORE any poll, then one jittered poll is scheduled.
  func testWakeReclassifiesBeforePolling() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    _ = await monitor.step(.codexPersonal)
    clock.advance(2 * 3_600)
    clock.jitter = 0.5
    monitor.didWake()
    XCTAssertEqual(runner.runCount, 1, "wake must not poll at once")
    XCTAssertEqual(
      monitor.account(for: .codexPersonal)?.state, .unavailable(reason: FreshnessClassifier.tooOldReason))
    XCTAssertEqual(
      monitor.schedule(for: .codexPersonal)?.nextPollAt,
      clock.now.addingTimeInterval(0.5 * PollPolicy().maxWakeJitter))
  }

  /// ⟲ Review #3/#4: a wake leaves exactly one loop per account, and no account polls at wake — each
  /// waits its jitter. Loop sleeps stop while the Mac sleeps (`sleepSystem`), as on the app's clock.
  func testWakeLeavesOneLoopPerAccountAndPollsAfterTheJitter() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([codexProbe(.codexPersonal), codexProbe(.codexWork)])
    monitor.start()
    await runner.waitForRuns(2)
    await waitUntil("both loops sleep after their first poll") { self.clock.sleeperCount == 2 }
    clock.sleepSystem(2 * 3_600)
    clock.jitter = 0.5
    monitor.didWake()
    await waitUntil("each restarted loop sleeps") { self.clock.sleepCalls == 4 }
    XCTAssertEqual(clock.sleeperCount, 2, "a wake left an old loop running beside the new one")
    XCTAssertEqual(runner.runCount, 2, "an account polled at wake, before its jitter")
    clock.advance(0.5 * PollPolicy().maxWakeJitter)
    await runner.waitForRuns(4)
  }

  /// ⟲ Review #5: a wake storm (five wakes in under a minute) polls once, not five times.
  func testAWakeStormPollsOnce() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    monitor.start()
    await runner.waitForRuns(1)
    await waitUntil("the loop sleeps after its first poll") { self.clock.sleeperCount == 1 }
    clock.sleepSystem(3_600)
    for _ in 0..<5 {
      monitor.didWake()
      await waitUntil("the loop sleeps again") { self.clock.sleeperCount == 1 }
      clock.advance(10)
    }
    await waitUntil("the loop sleeps again") { self.clock.sleeperCount == 1 }
    XCTAssertEqual(runner.runCount, 2)
  }

  // MARK: Accounts

  /// The monitor iterates whatever accounts it is given — four here, two on Chase's Mac.
  func testEveryGivenAccountIsPolledAndPublished() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let all: [Subscription] = [.claudePersonal, .claudeWork, .codexPersonal, .codexWork]
    let monitor = monitor(all.map { codexProbe($0) })
    await monitor.refresh()
    XCTAssertEqual(runner.runCount, 4)
    XCTAssertEqual(monitor.accounts.map(\.subscription), all)
    XCTAssertEqual(Set(monitor.quotaFacts.keys), Set(all))
  }

  /// ⟲ An account listed twice is one row and one probe — never two probes for one account (A7).
  func testAnAccountListedTwiceIsProbedOnce() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([codexProbe(), codexProbe()])
    await monitor.refresh()
    XCTAssertEqual(monitor.accounts.map(\.subscription), [.codexPersonal])
    XCTAssertEqual(runner.runCount, 1)
  }

  // MARK: Loops

  /// The started loop polls at once, sleeps on the clock, polls again when the interval has passed,
  /// and stops for good when usage goes off.
  func testStartedLoopPollsOnScheduleAndStopsWhenOff() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    monitor.start()
    await runner.waitForRuns(1)
    await waitUntil("the loop sleeps after its first poll") { self.clock.sleeperCount == 1 }
    clock.advance(PollPolicy().baseInterval)
    await runner.waitForRuns(2)
    await waitUntil("the loop sleeps after its second poll") { self.clock.sleeperCount == 1 }

    monitor.setEnabled(false)
    await waitUntil("turning usage off cancels the loop's sleep") { self.clock.sleeperCount == 0 }
    clock.advance(3_600)
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.runCount, 2)
  }

  /// ⟲ Review #2: the loop holds the monitor only weakly, so a monitor nobody keeps stops probing.
  func testAMonitorNobodyKeepsStopsProbing() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    var monitor: UsageMonitor? = UsageMonitor(
      probes: [codexProbe()], runner: runner, optIn: UsageOptIn(defaults: defaults), clock: clock.usageClock)
    weak var dropped = monitor
    monitor?.start()
    await runner.waitForRuns(1)
    await waitUntil("the loop sleeps after its first poll") { self.clock.sleeperCount == 1 }
    monitor = nil
    XCTAssertNil(dropped, "the poll loop kept the monitor alive")
    clock.advance(3_600)
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.runCount, 1, "a dropped monitor kept probing")
  }

  /// ⟲ Review #7: one threshold crossing yields one alert event, and the next poll of the same
  /// window yields none.
  func testOneThresholdCrossingYieldsOneAlert() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([hotProbe()])
    let (log, _) = subscribe(monitor)
    await monitor.refresh()
    await waitUntil("the crossing is reported") { log.alerts.count == 1 }
    clock.advance(60)
    await monitor.refresh()
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(log.alerts.map(\.threshold), [75])
    XCTAssertEqual(log.alerts.first?.window, .weekly)
    XCTAssertEqual(log.alerts.first?.subscription, .claudePersonal)
  }

  /// ⟲ Re-review #1a: a consumer that ends (a sidebar `.task` when the sidebar hides) ends only its
  /// own subscription — the next subscriber still gets the next crossing.
  func testAnEndedSubscriberDoesNotEndAlertsForTheNextOne() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([hotProbe()])
    let (_, first) = subscribe(monitor)
    first.cancel()
    await waitUntil("the ended subscription is removed") { monitor.alertSubscriberCount == 0 }
    let (log, _) = subscribe(monitor)
    await monitor.refresh()
    await waitUntil("the new subscriber gets the crossing") { log.alerts.count == 1 }
  }

  /// ⟲ Re-review #1b: two subscribers each get every crossing — they do not split them.
  func testEverySubscriberGetsEveryCrossing() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([hotProbe()])
    let (one, _) = subscribe(monitor)
    let (two, _) = subscribe(monitor)
    await monitor.refresh()
    await waitUntil("both subscribers get the crossing") { one.alerts.count == 1 && two.alerts.count == 1 }
  }

  /// ⟲ Re-review #1c: an ended subscription is dropped from the monitor — no leak.
  func testEndedSubscriptionsAreDropped() async {
    let monitor = monitor([hotProbe()])
    let (_, one) = subscribe(monitor)
    let (_, two) = subscribe(monitor)
    XCTAssertEqual(monitor.alertSubscriberCount, 2)
    one.cancel()
    two.cancel()
    await waitUntil("both ended subscriptions are dropped") { monitor.alertSubscriberCount == 0 }
  }

  /// ⟲ Review #4: loop sleeps run on a clock that stops while the Mac sleeps. (A declaration pin:
  /// real system sleep cannot run in a unit test.)
  func testLoopSleepsStopWhileTheMacSleeps() {
    XCTAssertEqual(String(describing: type(of: UsageClock.loopSleepClock)), "SuspendingClock")
  }

  /// ⟲ `stop()` ends every loop at once but leaves usage on, so the next `start()` resumes.
  func testStopEndsEveryLoopAndKeepsUsageOn() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor()
    monitor.start()
    await runner.waitForRuns(1)
    await waitUntil("the loop sleeps after its first poll") { self.clock.sleeperCount == 1 }
    monitor.stop()
    await waitUntil("stop cancels the loop's sleep") { self.clock.sleeperCount == 0 }
    clock.advance(3_600)
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(runner.runCount, 1)
    XCTAssertTrue(monitor.isEnabled)
    monitor.start()
    await runner.waitForRuns(2)
  }

  /// ⟲ The S2 spin: a pass that probed went straight into the next pass with no sleep. Here a zero
  /// interval makes every pass probe, so that version spawns probes back to back and this test fails
  /// at the `waitUntil` deadline (5 s). The clock never moves: a correct loop polls once, then sleeps.
  func testLoopSleepsBetweenPassesEvenWhenTheNextPollIsDue() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor(poll: PollPolicy(baseInterval: 0))
    monitor.start()
    await runner.waitForRuns(1)
    await waitUntil("the loop sleeps after a poll") { self.clock.sleeperCount == 1 }
    try? await Task.sleep(for: .milliseconds(100))
    let runs = runner.runCount
    monitor.setEnabled(false)
    XCTAssertEqual(runs, 1, "the loop polled again without sleeping")
  }

  // MARK: A reading requested (core-three F4, review-f4 B2)

  /// ⟲ A requested reading probes a healthy account on its next pass, and nothing while a failure backoff
  /// holds or usage is off.
  func testARequestedReadingProbesOnlyAHealthyAccount() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let healthy = monitor()
    _ = await healthy.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 1)
    clock.advance(60)
    healthy.requestReading(.codexPersonal)
    _ = await healthy.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 2)

    runner.result = ProbeRunResult(stdout: Data(), stderr: "", exitStatus: 15, timedOut: true, processID: 1)
    clock.advance(60)
    healthy.requestReading(.codexPersonal)
    _ = await healthy.step(.codexPersonal)
    XCTAssertEqual(healthy.schedule(for: .codexPersonal)?.consecutiveFailures, 1)
    clock.advance(60)
    healthy.requestReading(.codexPersonal)
    _ = await healthy.step(.codexPersonal)
    XCTAssertEqual(runner.runCount, 3, "a requested reading cut the backoff short")
    healthy.setEnabled(false)
    healthy.requestReading(.codexPersonal)
    let off = await healthy.step(.codexPersonal)
    XCTAssertNil(off)
    XCTAssertEqual(runner.runCount, 3)
  }

  // MARK: Near the limit (core-three F4 #4)

  /// One account that always reads 85 % of its 5-hour window.
  private func nearLimitProbe(_ subscription: Subscription) -> UsageAccountProbe {
    let resets = t0.addingTimeInterval(4 * 3_600)
    return UsageAccountProbe(
      subscription: subscription,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/\(subscription.label)"), arguments: [],
          environment: [:], workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, observedAt in
        .reading(
          UsageReading(
            plan: "pro", fiveHour: UsageWindow(usedPercent: 85, resetsAt: resets),
            weekly: UsageWindow(usedPercent: 40, resetsAt: resets.addingTimeInterval(86_400)),
            observedAt: observedAt, source: .live))
      })
  }

  /// ⟲ The monitor gives each account its provider's cadence: a Codex account at 85 % polls again in
  /// 60 s; a Claude account at 85 % keeps the base interval (its status line reports, PF12).
  func testEachAccountPollsAtItsProvidersNearLimitCadence() async {
    defaults.set(true, forKey: UsageOptIn.defaultsKey)
    let monitor = monitor([nearLimitProbe(.codexPersonal), nearLimitProbe(.claudePersonal)])
    _ = await monitor.step(.codexPersonal)
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(monitor.schedule(for: .codexPersonal)?.nextPollAt, t0.addingTimeInterval(60))
    XCTAssertEqual(monitor.schedule(for: .claudePersonal)?.nextPollAt, t0.addingTimeInterval(300))
  }
}

/// A clock the test moves by hand. A loop sleep SUSPENDS until `advance` moves time past its end (or
/// its task is cancelled) — it never returns at once, so a loop cannot run flat out on this clock.
/// Like the app's `SuspendingClock`, loop sleeps stop while the Mac sleeps: `sleepSystem` moves only
/// the wall time.
final class TestClock: @unchecked Sendable {
  private struct Sleeper {
    /// On the awake timeline.
    let until: TimeInterval
    let continuation: CheckedContinuation<Void, any Error>
  }

  private let lock = NSLock()
  private var current: Date
  /// Seconds the Mac has been awake since the start — what loop sleeps count.
  private var awake: TimeInterval = 0
  private var jitterValue = 0.0
  private var sleepers: [UUID: Sleeper] = [:]
  private var sleeps = 0
  /// Sleeps cancelled before their continuation was stored.
  private var cancelledEarly: Set<UUID> = []

  init(_ start: Date) { current = start }

  var now: Date { lock.withLock { current } }
  var jitter: Double {
    get { lock.withLock { jitterValue } }
    set { lock.withLock { jitterValue = newValue } }
  }
  /// How many loop sleeps are waiting on this clock.
  var sleeperCount: Int { lock.withLock { sleepers.count } }
  /// How many loop sleeps have started, ever.
  var sleepCalls: Int { lock.withLock { sleeps } }

  /// Time passes with the Mac awake: the wall clock and every loop sleep move.
  func advance(_ seconds: TimeInterval) {
    let due = lock.withLock {
      current += seconds
      awake += seconds
      let due = sleepers.filter { $0.value.until <= awake }
      due.keys.forEach { sleepers.removeValue(forKey: $0) }
      return due.values.map(\.continuation)
    }
    due.forEach { $0.resume() }
  }

  /// The Mac sleeps: the wall clock moves, loop sleeps do not.
  func sleepSystem(_ seconds: TimeInterval) {
    lock.withLock { current += seconds }
  }

  func sleep(_ seconds: TimeInterval) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let verdict: Result<Void, any Error>? = lock.withLock {
          if cancelledEarly.remove(id) != nil { return .failure(CancellationError()) }
          sleeps += 1
          if seconds <= 0 { return .success(()) }
          sleepers[id] = Sleeper(until: awake + seconds, continuation: continuation)
          return nil
        }
        if let verdict { continuation.resume(with: verdict) }
      }
    } onCancel: {
      let stored = lock.withLock {
        guard let sleeper = sleepers.removeValue(forKey: id) else {
          cancelledEarly.insert(id)
          return nil as CheckedContinuation<Void, any Error>?
        }
        return sleeper.continuation
      }
      stored?.resume(throwing: CancellationError())
    }
  }

  var usageClock: UsageClock {
    UsageClock(now: { self.now }, sleep: { try await self.sleep($0) }, jitterFraction: { self.jitter })
  }
}

/// Polls `condition` on the REAL clock (5 ms apart, never a busy spin) until it holds or `timeout`
/// passes. A condition that never holds fails the test in seconds instead of hanging it.
@MainActor
func waitUntil(
  _ what: String, timeout: Duration = .seconds(5), file: StaticString = #filePath, line: UInt = #line,
  _ condition: @MainActor () -> Bool
) async {
  let deadline = ContinuousClock.now + timeout
  while !condition() {
    guard ContinuousClock.now < deadline else {
      return XCTFail("timed out waiting for: \(what)", file: file, line: line)
    }
    try? await Task.sleep(for: .milliseconds(5))
  }
}

@MainActor
final class AlertLog {
  var alerts: [ThresholdAlert] = []
}

@MainActor
final class FinishedFlag {
  var isSet = false
}

/// Counts runs and answers each with `result` (default: the scripted stdout). `hold()` keeps every
/// run waiting until `release()`, so a test can act while a probe is in flight.
final class ScriptedRunner: ProbeRunning, @unchecked Sendable {
  private let lock = NSLock()
  private let stdout: Data
  private var count = 0
  private var isHolding = false
  private var held: [CheckedContinuation<Void, Never>] = []
  private var scripted: ProbeRunResult?

  init(stdout: Data) { self.stdout = stdout }

  var runCount: Int { lock.withLock { count } }
  var result: ProbeRunResult? {
    get { lock.withLock { scripted } }
    set { lock.withLock { scripted = newValue } }
  }

  func hold() { lock.withLock { isHolding = true } }

  func release() {
    let waiting = lock.withLock {
      isHolding = false
      defer { held = [] }
      return held
    }
    waiting.forEach { $0.resume() }
  }

  @MainActor
  func waitForRuns(_ runs: Int, file: StaticString = #filePath, line: UInt = #line) async {
    await waitUntil("\(runs) probe run(s), have \(runCount)", file: file, line: line) { self.runCount >= runs }
  }

  func run(_ command: ProbeCommand) async -> ProbeRunResult {
    let mustHold = lock.withLock {
      count += 1
      return isHolding
    }
    if mustHold {
      await withCheckedContinuation { continuation in
        let stillHolding = lock.withLock {
          if isHolding { held.append(continuation) }
          return isHolding
        }
        if !stillHolding { continuation.resume() }
      }
    }
    return result ?? ProbeRunResult(stdout: stdout, stderr: "", exitStatus: 0, timedOut: false, processID: 1)
  }
}
