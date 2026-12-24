import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// QA pass 3 B1: a live Run Now goes queued (behind another run) → taking its slot (this CommandOS's
/// run in flight, getting ready) → running (marked in `state.json`) → ended. The window's row must say
/// which, at each step, without waiting for a scheduler tick: live runs often end within the 60 s
/// tick, and the window showed "waiting" for the whole run.
@MainActor
final class PlaybookRunningStateTests: XCTestCase {
  private var fixture: ServiceFixture!
  private var gates: [Gate] = []

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    gates.forEach { $0.open() }
    fixture?.remove()
  }

  private func gate() -> Gate {
    let gate = Gate()
    gates.append(gate)
    return gate
  }

  private func row(_ engine: PlaybookEngine, _ key: PlaybookKey) -> PlaybookRowSnapshot? {
    engine.snapshot.projects.flatMap(\.rows).first { $0.key == key }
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

  /// ⟲ Run Now of an idle playbook: Running (with Stop) from the moment it starts getting ready, then
  /// the run it marked in `state.json` as soon as it marks it — no tick in between — then idle.
  func testRunNowShowsRunningAtOnceAndTheMarkedRunWithoutATick() async throws {
    let ready = gate()
    let agent = gate()
    fixture.freezeAtCheckCLI = ready
    fixture.agent = .wait(agent, report: ServiceFixture.report(title: "x"))
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let clickedAt = fixture.clock.now

    // Taking its slot: getting ready, not marked running yet.
    try await engine.runNow(key)
    XCTAssertNil(fixture.record(key)?.runningRunID)
    var shown = try XCTUnwrap(row(engine, key))
    XCTAssertEqual(shown.chip, .running, "a run getting ready did not show Running")
    XCTAssertFalse(shown.isQueued, "a run getting ready showed as waiting behind another run")
    XCTAssertEqual(shown.runningSince, clickedAt)

    // Running: the run marks itself in state.json, and the row follows with no tick.
    ready.open()
    await waitUntil("the run to mark itself running") { self.fixture.record(key)?.runningRunID != nil }
    let runID = try XCTUnwrap(fixture.record(key)?.runningRunID)
    await waitUntil("the row to show the running run") { self.row(engine, key)?.lastRun?.runID == runID }
    shown = try XCTUnwrap(row(engine, key))
    XCTAssertEqual(shown.record.runningRunID, runID)
    XCTAssertEqual(shown.chip, .running)
    XCTAssertFalse(shown.isQueued)
    XCTAssertEqual(shown.runningSince, clickedAt)
    XCTAssertNil(shown.lastRun?.outcome, "the running run showed an outcome")

    // Ended.
    agent.open()
    await engine.waitUntilIdle()
    shown = try XCTUnwrap(row(engine, key))
    XCTAssertEqual(shown.chip, .off)
    XCTAssertFalse(shown.isQueued)
    XCTAssertNil(shown.runningSince)
    guard case .completed = shown.lastRun?.outcome?.result else {
      return XCTFail("\(String(describing: shown.lastRun?.outcome))")
    }
  }

  /// ⟲ A run waiting behind another one shows as waiting (Stop drops it), not Running; the one in
  /// flight shows Running. Once the first ends, the waiting one runs.
  func testARunWaitingBehindAnotherShowsWaitingNotRunning() async throws {
    let agent = gate()
    fixture.agent = .wait(agent, report: ServiceFixture.report(title: "x"))
    let first = try fixture.project("one", playbooks: ["a": "manual"])
    let second = try fixture.project("two", playbooks: ["b": "manual"])
    let a = fixture.key("a", in: first)
    let b = fixture.key("b", in: second)
    let engine = fixture.makeEngine()
    await engine.start()

    try await engine.runNow(a)
    try await engine.runNow(b)

    let waiting = try XCTUnwrap(row(engine, b))
    XCTAssertTrue(waiting.isQueued)
    XCTAssertEqual(waiting.chip, .off)
    XCTAssertNil(waiting.runningSince)
    let running = try XCTUnwrap(row(engine, a))
    XCTAssertEqual(running.chip, .running)
    XCTAssertFalse(running.isQueued)

    agent.open()
    await engine.waitUntilIdle()
    XCTAssertEqual(fixture.requests.map(\.key), [a, b])
    XCTAssertEqual(row(engine, b)?.chip, .off)
    XCTAssertEqual(row(engine, b)?.isQueued, false)
  }
}
