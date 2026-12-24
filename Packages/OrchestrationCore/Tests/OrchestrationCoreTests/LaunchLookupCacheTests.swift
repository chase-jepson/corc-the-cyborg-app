import Foundation
import XCTest

@testable import OrchestrationCore

/// review-f2 B9: a launch on the main thread never waits on the user's config files.
final class LaunchLookupCacheTests: XCTestCase {
  private let key = LaunchLookupKey(accountConfigDirectory: "/private/tmp/home/.claude", launchDirectory: "/private/tmp/p")

  private final class Reads: @unchecked Sendable {
    let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    var reads: Int { lock.withLock { count } }
    func read() -> Bool {
      lock.withLock { count += 1 }
      _ = gate.wait(timeout: .now() + 2)
      return true
    }
  }

  /// ⟲ With nothing cached and no wait allowed, `answer` returns at once — the read runs on a thread of
  /// its own — and the next ask gets the answer; a second ask while it reads starts no second read.
  func testAnAnswerNeverWaitsOnTheRead() throws {
    let reads = Reads()
    let cache = LaunchLookupCache<Bool> { _ in reads.read() }

    let started = Date()
    let first = cache.answer(key)
    let second = cache.answer(key)

    XCTAssertNil(first)
    XCTAssertNil(second)
    XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "the answer waited on the read")
    reads.gate.signal()
    let deadline = Date().addingTimeInterval(3)
    while cache.answer(key) == nil, Date() < deadline { usleep(10_000) }
    XCTAssertEqual(cache.answer(key), true)
    reads.gate.signal()
    reads.gate.signal()
    XCTAssertLessThanOrEqual(reads.reads, 3)
  }

  /// ⟲ A caller that may wait (off the main thread) gets the answer within its time; one whose read runs
  /// out of time gets nil.
  func testACallerThatMayWaitReadsWithinItsTime() {
    let quick = LaunchLookupCache<Bool> { _ in false }
    XCTAssertEqual(quick.answer(key, waitingUpTo: 1), false)
    let slow = LaunchLookupCache<Bool> { _ in
      Thread.sleep(forTimeInterval: 0.5)
      return true
    }
    XCTAssertNil(slow.answer(key, waitingUpTo: 0.05))
  }

  /// ⟲ (review-f2 N1) An answer older than its maximum age counts as none: a main-thread caller gets nil
  /// (and a read starts), one that may wait reads it again. Up to that age it is the answer.
  func testAnAnswerOlderThanItsMaximumAgeCountsAsNone() {
    let clock = LookupClock()
    let reads = DeferredReads()
    let config = UserConfig(false)
    let cache = LaunchLookupCache<Bool>(
      maximumAge: 30, clock: { clock.now }, read: { _ in config.value }, startThread: reads.start)
    cache.warm(key)
    reads.runAll()
    config.value = true

    clock.advance(30)
    XCTAssertEqual(cache.answer(key), false, "an answer 30 s old counts")
    clock.advance(1)
    XCTAssertNil(cache.answer(key), "an answer 31 s old counted")
    XCTAssertEqual(cache.answer(key, waitingUpTo: 1), true, "a caller that may wait did not read again")
    reads.runAll()
    XCTAssertEqual(cache.answer(key), true)
  }

  /// ⟲ review-cx L3: the default clock is `LaunchLookupFreshness.now` — `CLOCK_MONOTONIC_RAW`, which keeps
  /// counting while the Mac sleeps — in the cache and in every launch lookup. `systemUptime` stops in a
  /// sleep, so a lookup read before one looked fresh after it. Pinned in the source: a Mac that has not
  /// slept since boot reads both clocks alike, so no run of the real clock tells them apart, and a test
  /// clock moved by a sleep's length passes with either default.
  func testTheDefaultClockKeepsCountingWhileTheMacSleeps() throws {
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/OrchestrationCore")
    let cache = try String(contentsOf: sources.appendingPathComponent("LaunchLookupCache.swift"), encoding: .utf8)
    let lookups = try String(contentsOf: sources.appendingPathComponent("AgentLaunchLookups.swift"), encoding: .utf8)
    for (name, text) in [("LaunchLookupCache", cache), ("AgentLaunchLookups", lookups)] {
      XCTAssertTrue(
        text.contains("clock: @escaping @Sendable () -> TimeInterval = LaunchLookupFreshness.now,"), "\(name)'s default clock")
      XCTAssertFalse(text.contains("systemUptime }"), "\(name) still defaults to a clock that stops in sleep")
    }
    XCTAssertTrue(cache.contains("TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000"))
    XCTAssertEqual(LaunchLookupFreshness.now(), TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9, accuracy: 1)
  }

  /// review-cx L3 on the real clocks, where they can tell (review-flagb LOW-2): on a Mac that has slept
  /// since boot, the lookup clock runs ahead of awake time (`CLOCK_UPTIME_RAW`) by the time asleep.
  /// Skipped on a Mac that has not slept since boot: the two read alike there.
  func testOnAMacThatHasSleptTheLookupClockRunsAheadOfAwakeTime() throws {
    var slept = timeval()
    var size = MemoryLayout<timeval>.size
    guard sysctlbyname("kern.sleeptime", &slept, &size, nil, 0) == 0, slept.tv_sec != 0 else {
      throw XCTSkip("This Mac has not slept since boot (kern.sleeptime is 0), so the lookup clock and awake time read alike.")
    }
    let awake = TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    XCTAssertGreaterThan(LaunchLookupFreshness.now() - awake, 0.5, "the lookup clock stopped while the Mac slept")
  }

  /// ⟲ An answer's age counts from the START of its read: a file changed while a slow read ran may be
  /// missing from it.
  func testAnAnswersAgeCountsFromTheStartOfItsRead() {
    let clock = LookupClock()
    let reads = DeferredReads()
    let cache = LaunchLookupCache<Bool>(
      maximumAge: 30, clock: { clock.now },
      read: { _ in
        clock.advance(20)
        return false
      }, startThread: reads.start)
    cache.warm(key)
    reads.runAll()

    clock.advance(11)

    XCTAssertNil(cache.answer(key), "31 s after the read started, 11 s after it ended, the answer counted")
  }

  /// ⟲ A read that started earlier and ended later never replaces a newer answer.
  func testAnOlderReadNeverReplacesANewerAnswer() {
    let clock = LookupClock()
    let gate = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let calls = UserConfig(0)
    let cache = LaunchLookupCache<String>(
      maximumAge: 30, clock: { clock.now },
      read: { _ in
        calls.value += 1
        guard calls.value == 1 else { return "new" }
        started.signal()
        _ = gate.wait(timeout: .now() + 3)
        return "old"
      },
      startThread: { body in
        Thread.detachNewThread {
          body()
          finished.signal()
        }
      })

    cache.warm(key)
    XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
    clock.advance(5)
    XCTAssertEqual(cache.answer(key, waitingUpTo: 1), "new")
    gate.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)

    clock.advance(1)
    XCTAssertEqual(cache.answer(key), "new", "the older read's answer replaced the newer one")
    _ = finished.wait(timeout: .now() + 3)
  }

  /// ⟲ (corc4's B9 ruling) A main-thread launch with no answer yet still gets CommandOS's status line —
  /// with no chained command, so the meter and rotation run — and its launch builds the helper with no
  /// user command; only a bounded read that ran out of time passes none of ours (LOW-2).
  func testAColdMainThreadLaunchStillInstallsTheStatusLine() throws {
    let cold = ClaudeStatusLineResolver.Lookup.withoutAnswer(couldWait: false)
    XCTAssertEqual(cold, .none)
    XCTAssertNil(cold.statusLine)
    XCTAssertEqual(ClaudeStatusLineResolver.Lookup.withoutAnswer(couldWait: true), .unknown)
    let automation = AutomationLaunchArgumentsTests.automation(statusLine: cold.statusLine)
    let settings = try AutomationLaunchArgumentsTests.settings(
      try AutomationLaunchArgumentsTests.request(.claudePersonal, automation).arguments)
    let command = try XCTUnwrap((settings["statusLine"] as? [String: Any])?["command"] as? String)
    let words = try ShellCommandRunner.arguments(of: command)
    XCTAssertTrue(words.contains("statusline"), command)
    XCTAssertFalse(words.contains("--"), "a user command was chained: \(command)")
  }
}
