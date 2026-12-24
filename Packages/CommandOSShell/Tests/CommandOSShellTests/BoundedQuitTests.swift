import XCTest

@testable import CommandOSShell

/// The quit runner's behavior (step 6 I0b fix round 1, MUST-1). Every wait is bounded.
@MainActor
final class BoundedQuitTests: XCTestCase {
  /// Counts calls on the main actor.
  private final class Counter {
    var value = 0
  }

  private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
  }

  /// ⟲ `run` returns at once, even when the stop hangs.
  func testRunReturnsAtOnce() {
    let quit = BoundedQuit()
    let start = ContinuousClock.now
    quit.run(limit: .seconds(30), work: { try? await Task.sleep(for: .seconds(30)) }, finish: {})
    XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(50))
  }

  /// ⟲ The stop ends first: finish runs once, at once, and the timer never fires it again later.
  func testStopEndingFirstFinishesOnceAtOnce() async {
    let quit = BoundedQuit()
    let finishes = Counter()
    let start = ContinuousClock.now
    quit.run(
      limit: .milliseconds(400), work: { try? await Task.sleep(for: .milliseconds(20)) },
      finish: { finishes.value += 1 })
    await waitUntil { finishes.value >= 1 }
    XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(300), "finish waited for the limit")
    try? await Task.sleep(for: .milliseconds(600))  // past the limit: a live timer would fire again
    XCTAssertEqual(finishes.value, 1)
  }

  /// ⟲ The limit comes first (the stop never ends): finish runs once, at the limit.
  func testLimitFirstFinishesOnceAtTheLimit() async {
    let quit = BoundedQuit()
    let finishes = Counter()
    let start = ContinuousClock.now
    quit.run(
      limit: .milliseconds(200), work: { try? await Task.sleep(for: .milliseconds(400)) },
      finish: { finishes.value += 1 })
    await waitUntil { finishes.value >= 1 }
    let elapsed = ContinuousClock.now - start
    XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(150), "finish came before the limit")
    XCTAssertLessThan(elapsed, .milliseconds(380), "finish waited for the stop")
    try? await Task.sleep(for: .milliseconds(500))  // the stop ends inside this wait
    XCTAssertEqual(finishes.value, 1, "the stop ending fired finish a second time")
  }

  /// ⟲ The stop and the limit end in the same turn, 20 times: exactly 20 finishes, never 40 (a double reply to ⌘Q).
  func testStopAndLimitInTheSameTurnFinishExactlyOnceEach() async {
    let finishes = Counter()
    for turn in 0..<20 {
      let quit = BoundedQuit()
      quit.run(
        limit: .milliseconds(10), work: { try? await Task.sleep(for: .milliseconds(10)) },
        finish: { finishes.value += 1 })
      await waitUntil { finishes.value > turn }
      try? await Task.sleep(for: .milliseconds(40))  // a second fire of this turn would land here
    }
    XCTAssertEqual(finishes.value, 20)
  }

  /// ⟲ `finish` runs on the main actor (the closure type says so; this checks the thread).
  func testFinishRunsOnTheMainThread() async {
    let quit = BoundedQuit()
    let seen = Counter()
    quit.run(limit: .milliseconds(50), work: { try? await Task.sleep(for: .seconds(30)) }, finish: {
      if Thread.isMainThread { seen.value += 1 }
    })
    await waitUntil { seen.value >= 1 }
    XCTAssertEqual(seen.value, 1)
  }

  /// ⟲ A second call while a quit is in flight JOINS it: the stop runs once, each call's finish runs once, when the
  /// single stop ends.
  func testASecondCallJoinsTheQuitInFlight() async {
    let quit = BoundedQuit()
    let stops = Counter()
    let finishes = Counter()
    let work: @MainActor () async -> Void = {
      stops.value += 1
      try? await Task.sleep(for: .milliseconds(80))
    }
    quit.run(limit: .seconds(5), work: work, finish: { finishes.value += 1 })
    quit.run(limit: .seconds(5), work: work, finish: { finishes.value += 10 })
    XCTAssertEqual(finishes.value, 0)
    await waitUntil { finishes.value >= 11 }
    try? await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(stops.value, 1, "the stop ran twice")
    XCTAssertEqual(finishes.value, 11, "each call's finish must run exactly once")
  }

  /// ⟲ A call after the first call's limit passed, while the stop still runs, finishes at once and starts no new stop.
  func testACallAfterTheLimitFinishesAtOnceWithoutAnotherStop() async {
    let quit = BoundedQuit()
    let stops = Counter()
    let finishes = Counter()
    let work: @MainActor () async -> Void = {
      stops.value += 1
      try? await Task.sleep(for: .milliseconds(400))
    }
    quit.run(limit: .milliseconds(50), work: work, finish: { finishes.value += 1 })
    await waitUntil { finishes.value >= 1 }
    quit.run(limit: .seconds(5), work: work, finish: { finishes.value += 10 })
    XCTAssertEqual(finishes.value, 11)
    XCTAssertEqual(stops.value, 1)
    try? await Task.sleep(for: .milliseconds(600))  // the stop ends inside this wait
    XCTAssertEqual(finishes.value, 11, "the late joiner finished a second time")
    XCTAssertEqual(stops.value, 1)
  }

  /// ⟲ A caller that drops its reference mid-stop still gets its finish, once (the tasks hold the runner).
  func testAReleasedRunnerStillFinishesOnce() async {
    let finishes = Counter()
    do {
      let quit = BoundedQuit()
      quit.run(
        limit: .seconds(5), work: { try? await Task.sleep(for: .milliseconds(50)) }, finish: { finishes.value += 1 })
    }
    await waitUntil { finishes.value >= 1 }
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(finishes.value, 1)
    let limited = Counter()
    do {
      let quit = BoundedQuit()
      quit.run(
        limit: .milliseconds(50), work: { try? await Task.sleep(for: .milliseconds(300)) },
        finish: { limited.value += 1 })
    }
    await waitUntil { limited.value >= 1 }
    try? await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(limited.value, 1)
  }
}
