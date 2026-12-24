import XCTest
import SessionAllocation
@testable import UsageCore

/// S1.5 — poll timing: base, wake-at-reset, rollover fast-poll, backoff cap, refresh debounce,
/// one in flight, join-on-refresh, wake jitter, back off after a timeout (A7).
final class PollScheduleTests: XCTestCase {
  // A whole minute, so reset times read to the minute stay exact.
  private let t0 = Date(timeIntervalSince1970: 1_790_000_040)
  private let policy = PollPolicy()

  private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  private func reading(resets: [Date] = [], observedAt: Date? = nil) -> ProbeOutcome {
    let windows = resets.map { UsageWindow(usedPercent: 10, resetsAt: $0) }
    return .reading(
      UsageReading(
        plan: nil, fiveHour: windows.first, weekly: windows.dropFirst().first,
        observedAt: observedAt ?? t0, source: .live))
  }

  func testFirstTickStartsAProbeAndCountsItInFlight() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    XCTAssertEqual(schedule.tick(now: at(-1)), .wait(until: t0))
    XCTAssertEqual(schedule.tick(now: t0), .startProbe)
    XCTAssertTrue(schedule.isInFlight)
  }

  func testSuccessSchedulesTheBaseInterval() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(), now: t0)
    XCTAssertEqual(schedule.nextPollAt, at(300))
  }

  func testWakesJustAfterAKnownReset() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(resets: [at(120), at(9_999)]), now: t0)
    XCTAssertEqual(schedule.nextPollAt, at(125))
  }

  /// ⟲ A reading that still reports a passed reset has not rolled over: poll fast.
  func testRolloverNotShownYetPollsFast() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: at(125))
    schedule.probeFinished(reading(resets: [at(120)]), now: at(125))
    XCTAssertEqual(schedule.nextPollAt, at(155))
    // Long after the reset the fast poll stops.
    _ = schedule.tick(now: at(800))
    schedule.probeFinished(reading(resets: [at(120)]), now: at(800))
    XCTAssertEqual(schedule.nextPollAt, at(1_100))
  }

  /// ⟲ Backoff 5 → 10 → 20 → 30 min, capped.
  func testFailureBackoffStepsUpToTheCap() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    var now = t0
    var waits: [TimeInterval] = []
    for _ in 0..<6 {
      XCTAssertEqual(schedule.tick(now: now), .startProbe)
      schedule.probeFinished(.failure(.providerError), now: now)
      waits.append(schedule.nextPollAt.timeIntervalSince(now))
      now = schedule.nextPollAt
    }
    XCTAssertEqual(waits, [300, 600, 1_200, 1_800, 1_800, 1_800])
    schedule.probeFinished(reading(), now: now)
    XCTAssertEqual(schedule.consecutiveFailures, 0)
  }

  /// ⟲ S0 finding 1: a replayed snapshot means the fetch failed (429 / rejected sign-in) — back off.
  func testFallbackSnapshotBacksOffLikeAFailure() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    let replayed = UsageReading(plan: nil, fiveHour: nil, weekly: nil, observedAt: t0, source: .fallbackSnapshot)
    schedule.probeFinished(.reading(replayed), now: t0)
    XCTAssertEqual(schedule.consecutiveFailures, 1)
    _ = schedule.tick(now: at(300))
    schedule.probeFinished(.reading(replayed), now: at(300))
    XCTAssertEqual(schedule.nextPollAt, at(900), "second step of the backoff")
  }

  /// ⟲ S0 finding 3: a reset reported up to ~0.6 s early (…59.71 for 120.29) still wakes after
  /// the latest jittered reset — the grace covers the jitter.
  func testWakeAtResetLandsAfterTheJitteredReset() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(resets: [at(119.71)]), now: t0)
    XCTAssertGreaterThan(schedule.nextPollAt, at(120.29 + 1))
    XCTAssertLessThanOrEqual(schedule.nextPollAt, at(125))
  }

  /// ⟲ A7: after a timeout, nothing respawns right away.
  func testTimeoutBacksOffInsteadOfRespawning() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(.failure(.timedOut), now: at(20))
    XCTAssertEqual(schedule.tick(now: at(21)), .wait(until: at(320)))
  }

  /// ⟲ One in flight: neither a tick nor a Refresh spawns a second probe; Refresh joins.
  func testRefreshDuringARunningProbeJoinsIt() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    XCTAssertEqual(schedule.tick(now: t0), .startProbe)
    XCTAssertEqual(schedule.refreshRequested(now: at(1)), .joinInFlight)
    XCTAssertEqual(schedule.tick(now: at(400)), .joinInFlight)
  }

  func testRefreshIsDebounced() {
    var schedule = PollSchedule(policy: policy, firstPollAt: at(9_999))
    XCTAssertEqual(schedule.refreshRequested(now: t0), .startProbe)
    schedule.probeFinished(reading(), now: at(1))
    XCTAssertEqual(schedule.refreshRequested(now: at(10)), .wait(until: at(30)))
    XCTAssertEqual(schedule.refreshRequested(now: at(30)), .startProbe)
  }

  /// ⟲ No request burst: 10 instant failures + 5 Refresh taps in one minute → at most 4 probes
  /// (the first automatic poll + one Refresh per 30 s debounce), never one per tap or per failure.
  func testNoRequestBurstUnderFailuresAndRefreshTaps() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    var started = 0
    let taps: Set<Int> = [0, 15, 30, 45, 60]
    var failures = 0
    for second in 0...60 {
      let now = at(TimeInterval(second))
      var actions = [schedule.tick(now: now)]
      if taps.contains(second) { actions.append(schedule.refreshRequested(now: now)) }
      for action in actions where action == .startProbe {
        started += 1
        if failures < 10 {
          failures += 1
          schedule.probeFinished(.failure(.providerError), now: now)
        }
      }
    }
    XCTAssertLessThanOrEqual(started, 4)
  }

  /// ⟲ Wake from sleep: one poll after the injected jitter, not at once for every account.
  func testWakeSchedulesOneJitteredPoll() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(), now: t0)
    schedule.didWake(now: at(60), jitterFraction: 0.5)
    XCTAssertEqual(schedule.nextPollAt, at(75))
    XCTAssertEqual(schedule.tick(now: at(70)), .wait(until: at(75)))
    XCTAssertEqual(schedule.tick(now: at(75)), .startProbe)
  }

  func testWakeDoesNotCutABackoffShort() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(.failure(.timedOut), now: t0)
    schedule.didWake(now: at(10), jitterFraction: 0)
    XCTAssertEqual(schedule.nextPollAt, at(300))
  }

  /// ⟲ A wake storm polls once: a wake within `wakeDebounce` of the last accepted wake is ignored.
  func testWakeWithinTheDebounceIsIgnored() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(), now: t0)
    XCTAssertTrue(schedule.didWake(now: at(100), jitterFraction: 0))
    XCTAssertEqual(schedule.tick(now: at(100)), .startProbe)
    schedule.probeFinished(reading(), now: at(101))
    XCTAssertFalse(schedule.didWake(now: at(130), jitterFraction: 0))
    XCTAssertEqual(schedule.nextPollAt, at(401))
    XCTAssertTrue(schedule.didWake(now: at(160), jitterFraction: 0))
    XCTAssertEqual(schedule.nextPollAt, at(160))
  }

  /// ⟲ Usage off → on keeps a failure backoff (A7): an account that just timed out is not respawned.
  func testRestartKeepsAFailureBackoff() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(.failure(.timedOut), now: t0)
    let restarted = schedule.restarted(now: at(10))
    XCTAssertEqual(restarted.consecutiveFailures, 1)
    XCTAssertEqual(restarted.nextPollAt, at(300))
    XCTAssertEqual(schedule.consecutiveFailures, 1, "restarted returns a copy")
  }

  // MARK: Near the limit (core-three F4 #4)

  private func used(fiveHour: Double?, weekly: Double, model: Double? = nil, source: UsageSource = .live) -> ProbeOutcome {
    .reading(
      UsageReading(
        plan: nil, fiveHour: fiveHour.map { UsageWindow(usedPercent: $0, resetsAt: at(9_000)) },
        weekly: UsageWindow(usedPercent: weekly, resetsAt: at(99_000)),
        perModel: model.map { ["gpt-6-sol": UsageWindow(usedPercent: $0, resetsAt: at(99_000))] } ?? [:],
        observedAt: t0, source: source))
  }

  /// ⟲ A Codex account at 80 % or more of any window polls every 60 s: Codex has no status line, so a
  /// poll is the only way its pane learns how close it is.
  func testACodexAccountNearItsLimitPollsEveryMinute() {
    for outcome in [used(fiveHour: 80, weekly: 10), used(fiveHour: nil, weekly: 93), used(fiveHour: 5, weekly: 5, model: 81)] {
      var schedule = PollSchedule(policy: policy, firstPollAt: t0, provider: .codex)
      _ = schedule.tick(now: t0)
      schedule.probeFinished(outcome, now: t0)
      XCTAssertEqual(schedule.nextPollAt, at(60), "\(outcome)")
    }
  }

  /// ⟲ Below the line, and for a Claude account (its pane's status line reports its rate limits, PF12),
  /// the base interval stays.
  func testOnlyACodexAccountAtTheLinePollsFaster() {
    var below = PollSchedule(policy: policy, firstPollAt: t0, provider: .codex)
    _ = below.tick(now: t0)
    below.probeFinished(used(fiveHour: 79.9, weekly: 50), now: t0)
    XCTAssertEqual(below.nextPollAt, at(300))
    for provider in [Provider.claude, nil] {
      var other = PollSchedule(policy: policy, firstPollAt: t0, provider: provider)
      _ = other.tick(now: t0)
      other.probeFinished(used(fiveHour: 95, weekly: 50), now: t0)
      XCTAssertEqual(other.nextPollAt, at(300), "\(String(describing: provider))")
    }
  }

  /// ⟲ A7: the near-limit cadence never cuts a failure backoff short — a failure, a timeout or a
  /// replayed snapshot of a near-limit account still waits its backoff step, not 60 s.
  func testTheNearLimitCadenceRespectsTheBackoff() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0, provider: .codex)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(used(fiveHour: 90, weekly: 50), now: t0)
    XCTAssertEqual(schedule.nextPollAt, at(60))
    _ = schedule.tick(now: at(60))
    schedule.probeFinished(.failure(.timedOut), now: at(60))
    XCTAssertEqual(schedule.nextPollAt, at(360))
    _ = schedule.tick(now: at(360))
    schedule.probeFinished(used(fiveHour: 90, weekly: 50, source: .fallbackSnapshot), now: at(360))
    XCTAssertEqual(schedule.nextPollAt, at(960), "a replayed snapshot is a failure, near the limit too")
    XCTAssertEqual(schedule.tick(now: at(420)), .wait(until: at(960)))
  }

  /// A reset sooner than the minute, or a rollover still pending, keeps its own (earlier) time.
  func testTheNearLimitCadenceKeepsAnEarlierReset() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0, provider: .codex)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(
      .reading(UsageReading(
        plan: nil, fiveHour: UsageWindow(usedPercent: 99, resetsAt: at(20)), weekly: nil, observedAt: t0,
        source: .live)),
      now: t0)
    XCTAssertEqual(schedule.nextPollAt, at(25))
  }

  // MARK: A reading requested (core-three F4, review-f4 B2)

  /// ⟲ A limit watch asks for a reading after a wake: a healthy account's next poll comes now.
  func testARequestedReadingPullsTheNextPollToNow() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(), now: t0)
    schedule.readingRequested(now: at(120))
    XCTAssertEqual(schedule.nextPollAt, at(120))
    XCTAssertEqual(schedule.tick(now: at(120)), .startProbe)
  }

  /// ⟲ A7: a requested reading never cuts a failure backoff short, and joins a running probe.
  func testARequestedReadingHoldsTheBackoff() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(.failure(.timedOut), now: t0)
    schedule.readingRequested(now: at(60))
    XCTAssertEqual(schedule.nextPollAt, at(300))
    var running = PollSchedule(policy: policy, firstPollAt: t0)
    _ = running.tick(now: t0)
    running.readingRequested(now: at(1))
    XCTAssertEqual(running.tick(now: at(1)), .joinInFlight)
  }

  /// ⟲ Requests right after a poll wait out the refresh debounce: several panes asking at one wake poll
  /// once, never in a burst.
  func testRequestedReadingsRightAfterAPollWaitTheDebounce() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    _ = schedule.tick(now: t0)
    schedule.probeFinished(reading(), now: at(10))
    schedule.readingRequested(now: at(12))
    schedule.readingRequested(now: at(13))
    XCTAssertEqual(schedule.nextPollAt, at(40))
  }

  /// A healthy account polls at once after off → on; the probe that was running no longer counts.
  func testRestartOfAHealthySchedulePollsNow() {
    var schedule = PollSchedule(policy: policy, firstPollAt: t0)
    XCTAssertEqual(schedule.tick(now: t0), .startProbe)
    let restarted = schedule.restarted(now: at(10))
    XCTAssertFalse(restarted.isInFlight)
    XCTAssertEqual(restarted.nextPollAt, at(10))
  }
}
