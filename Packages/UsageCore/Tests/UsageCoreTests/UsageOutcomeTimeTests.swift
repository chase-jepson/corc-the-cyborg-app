import SessionAllocation
import XCTest
@testable import UsageCore

/// review-pp5 LOW-1 — usage says when it learned each answer, and tells the app each time a probe's
/// result is published, so readiness can weigh it against the sign-in check's time.
@MainActor
final class UsageOutcomeTimeTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)

  private func monitor(_ script: OutcomeScript, clock: TestClock, switchBox: OptInBox) -> UsageMonitor {
    let probe = UsageAccountProbe(
      subscription: .claudePersonal,
      makeCommand: {
        ProbeCommand(
          executableURL: URL(fileURLWithPath: "/private/tmp/usage-tests/claude"), arguments: [], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), standardInput: Data(), timeout: 1,
          isAnswered: { _ in true })
      },
      parse: { _, _ in script.outcome })
    return UsageMonitor(
      probes: [probe], runner: ScriptedRunner(stdout: Data()),
      optIn: UsageOptIn(load: { switchBox.isEnabled }, save: { switchBox.isEnabled = $0 }), clock: clock.usageClock)
  }

  private var reading: ProbeOutcome {
    .reading(UsageReading(plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 20), observedAt: t0, source: .live))
  }

  /// ⟲ The answer's time is when its probe finished — for a reading and for a "not signed in" — and
  /// none while usage is off or before the first probe. Readiness dates a "not signed in" by it, and a
  /// reading by when its numbers are from (review-pp5 LOW-A).
  func testOutcomeTimeIsWhenTheProbeFinished() async {
    let clock = TestClock(t0)
    let switchBox = OptInBox(isEnabled: true)
    let script = OutcomeScript(.failure(.notSignedIn))
    let monitor = monitor(script, clock: clock, switchBox: switchBox)
    defer { monitor.stop() }
    XCTAssertNil(monitor.account(for: .claudePersonal)?.outcomeAt)

    clock.advance(5)
    _ = await monitor.step(.claudePersonal)
    let failed = monitor.account(for: .claudePersonal)
    XCTAssertEqual(failed?.outcomeAt, t0.addingTimeInterval(5))
    XCTAssertEqual(ReadinessSignalMapper.signalDate(for: failed, policy: monitor.freshnessPolicy), t0.addingTimeInterval(5))

    script.outcome = reading
    clock.advance(PollPolicy().backoffSteps[0])
    _ = await monitor.step(.claudePersonal)
    let read = monitor.account(for: .claudePersonal)
    XCTAssertEqual(read?.outcomeAt, t0.addingTimeInterval(5 + PollPolicy().backoffSteps[0]))
    // The script's reading says it was observed at t0, with no fetch time: a snapshot up to 60 s old.
    XCTAssertEqual(ReadinessSignalMapper.signalDate(for: read, policy: monitor.freshnessPolicy), t0.addingTimeInterval(-60))

    monitor.setEnabled(false)
    XCTAssertNil(monitor.account(for: .claudePersonal)?.outcomeAt)
    XCTAssertNil(ReadinessSignalMapper.signalDate(for: monitor.account(for: .claudePersonal), policy: monitor.freshnessPolicy))
  }

  /// ⟲ An answer usage cannot read as a sign-in signal (here: rate limited) has no time to weigh.
  func testUnknownSignalHasNoTime() async {
    let clock = TestClock(t0)
    let monitor = monitor(OutcomeScript(.failure(.rateLimited)), clock: clock, switchBox: OptInBox(isEnabled: true))
    defer { monitor.stop() }
    _ = await monitor.step(.claudePersonal)
    let account = monitor.account(for: .claudePersonal)
    XCTAssertNotNil(account?.outcomeAt)
    XCTAssertEqual(ReadinessSignalMapper.signal(for: account), .unknown)
    XCTAssertNil(ReadinessSignalMapper.signalDate(for: account, policy: monitor.freshnessPolicy))
  }

  /// ⟲ Each published probe result reaches `didFinishProbe`, with the account as it now reads.
  func testEachProbeResultReachesTheHook() async {
    let clock = TestClock(t0)
    let monitor = monitor(OutcomeScript(reading), clock: clock, switchBox: OptInBox(isEnabled: true))
    defer { monitor.stop() }
    var seen: [AccountUsage] = []
    monitor.didFinishProbe = { seen.append($0) }
    _ = await monitor.step(.claudePersonal)
    XCTAssertEqual(seen.count, 1)
    XCTAssertEqual(seen.first, monitor.account(for: .claudePersonal))
    XCTAssertEqual(ReadinessSignalMapper.signal(for: seen.first), .signedIn)
  }

  // MARK: review-pp5 LOW-A

  private func account(_ state: UsageState, outcomeAt: Date) -> AccountUsage {
    AccountUsage(
      subscription: .claudePersonal, state: state,
      quota: QuotaFactsMapper.map(state, subscription: .claudePersonal, now: outcomeAt), isRefreshing: false,
      outcomeAt: outcomeAt)
  }

  private func reading(observedAt: Date, dataAsOf: Date? = nil, source: UsageSource) -> UsageReading {
    UsageReading(
      plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 20), observedAt: observedAt, dataAsOf: dataAsOf,
      source: source)
  }

  /// ⟲ A reading is dated by when its numbers are from, not by when it arrived: a CLI answer without
  /// its own fetch time may be a shared snapshot up to 60 s old; a fetch time counts when it gives one;
  /// a rollout event carries its own time.
  func testAReadingIsDatedByWhenItsNumbersAreFrom() {
    let policy = FreshnessPolicy()
    let arrived = t0.addingTimeInterval(100)

    let snapshot = account(.fresh(reading(observedAt: arrived, source: .live)), outcomeAt: arrived)
    XCTAssertEqual(ReadinessSignalMapper.signalDate(for: snapshot, policy: policy), t0.addingTimeInterval(40))
    let fetched = account(
      .fresh(reading(observedAt: arrived, dataAsOf: t0.addingTimeInterval(90), source: .live)), outcomeAt: arrived)
    XCTAssertEqual(ReadinessSignalMapper.signalDate(for: fetched, policy: policy), t0.addingTimeInterval(90))
    let rollout = account(.stale(reading(observedAt: t0, source: .rollout)), outcomeAt: arrived)
    XCTAssertEqual(ReadinessSignalMapper.signalDate(for: rollout, policy: policy), t0)
  }

  /// ⟲ The reviewer's case: usage reads "signed in" steadily; Chase signs out, and a check sees it. A
  /// usage reading that arrives 30 s later may still be the snapshot from before the sign-out, so it
  /// must not win — readiness stays "signed out". One that arrives 90 s later is newer even as a
  /// 60 s-old snapshot, so it counts.
  func testASnapshotFromBeforeASignOutDoesNotHideIt() {
    func readiness(readingArrivesAfter delay: TimeInterval) -> AccountReadiness {
      let arrived = t0.addingTimeInterval(delay)
      let usage = account(.fresh(reading(observedAt: arrived, source: .live)), outcomeAt: arrived)
      return AccountReadiness(
        AccountReadinessFacts(
          isInstalled: true, hasAccountFolder: true, usage: ReadinessSignalMapper.signal(for: usage),
          usageAt: ReadinessSignalMapper.signalDate(for: usage, policy: FreshnessPolicy()), signInCheck: .signedOut,
          signInCheckAt: t0))
    }

    XCTAssertEqual(readiness(readingArrivesAfter: 30), .signedOut, "a snapshot from before the check hid its sign-out")
    XCTAssertEqual(readiness(readingArrivesAfter: 90), .ready)
  }
}
