import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark8 item 5 (review-mark round 2 R4): the held Continue waits while hooks of the fresh session's CLI still run in its Stop phase, and never goes into it. Its look is bounded:
/// one that can't read in time holds as one that found them still running. After 5 minutes on the same hook, the fresh session's banner says why, and Continue goes on waiting.
final class ContinueHoldTests: XCTestCase {
  private let root: Int32 = 95_000
  private var hook: ProtectedOperation { ProtectedOperation(kind: .process, name: "node", pid: 95_001, parent: root, cliOwn: .hook) }
  private var successor: Generation { Generation(rawValue: 2)! }

  /// The newest status the coordinator published.
  private func latest(_ fixture: RotationFixture) -> RotationStatus? { fixture.statuses.all.last }

  /// ⟲ Mutants "an unreadable look is clear" and "the look is unbounded": the look before Continue doesn't answer. Within a moment it counts as one that found the hook still
  /// running: no Continue, and the run's end never waits on it (lane-mark12 item 5). Once that look answers clear, the next reading of the fresh session at its prompt types it.
  func testAStuckLookHoldsContinue() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setStopPhaseGate((generation: 2, gate: gate))
    let started = Date()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()

    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the run waited on the stuck look")
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.log.contains("write#2"), false, "Continue went in on a look that couldn't read")
    await expectEqual(await fixture.coordinator.pendingContinue?.generation, successor)

    await fixture.control.setStopPhaseGate(nil)
    gate.signal()
    for _ in 0..<500 {
      guard await !fixture.coordinator.continueLooks.isEmpty else { break }
      try await Task.sleep(nanoseconds: 5_000_000)
    }
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))

    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the held Continue never went in")
  }

  /// ⟲ lane-mark12 item 5 (review-mark3 R5-4), mutants "a tick starts a look while one is in flight" and "a tick waits out the look": the fresh session's look is stuck. Across 10
  /// ticks while it prints through its hook, only that one look runs; no tick waits on it, and the owner's Cancel is handled at once: Continue drops, and nothing is typed. Before,
  /// each tick waited up to the 5 s read deadline while ticks came every second, and Cancel queued behind them, each timed-out look leaving its task behind.
  func testAStuckLookRunsOnceAndNeverHoldsUpThePipeline() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setStopPhaseGate((generation: 2, gate: gate))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")

    let printing = RotationInputState.busy("The session is still printing.")
    for index in 0..<10 {
      let tick = Date()
      await fixture.coordinator.observe(fixture.observation(successor, input: printing, cliHelpers: [hook]))
      XCTAssertLessThan(Date().timeIntervalSince(tick), 1, "tick \(index) waited on the stuck look")
    }
    let looks = await fixture.control.stopPhaseAgents.filter { $0.generation == successor }.count
    XCTAssertEqual(looks, 1, "more than one look in flight")

    let cancel = Date()
    await fixture.coordinator.command(.cancel)
    XCTAssertLessThan(Date().timeIntervalSince(cancel), 0.5, "Cancel queued behind the look")
    await expectNil(await fixture.coordinator.pendingContinue)
    await expectEqual(await fixture.log.contains("write#2"), false)
    gate.signal()
  }

  /// ⟲ Mutants "no words" and "words at once": the fresh session's hook runs on. Continue waits; at 4:59 the banner says nothing of it, at 5:00 it says "Your CLI is still running
  /// node. Corc sends Continue once it ends." and Continue still waits. Once the hook ends, Continue goes in, and the words go.
  func testAfterFiveMinutesOnTheSameHookTheBannerSaysWhy() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueStopPhaseScans([[], [hook], [hook], [hook], []])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertNil(latest(fixture)?.continueHoldWords)

    fixture.clock.advance(by: RotationCoordinator.continueHoldWordsAfter - 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    XCTAssertNil(latest(fixture)?.continueHoldWords, "words before 5 minutes")
    await expectEqual(await fixture.log.contains("write#2"), false)

    fixture.clock.advance(by: 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    XCTAssertEqual(latest(fixture)?.continueHoldWords, "Your CLI is still running node. Corc sends Continue once it ends.")
    XCTAssertEqual(latest(fixture)?.continueHeldBy, [hook])
    await expectEqual(await fixture.log.contains("write#2"), false, "Continue went into the Stop phase")

    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the held Continue never went in")
    XCTAssertNil(latest(fixture)?.continueHoldWords, "the words stayed")
  }

  /// ⟲ lane-mark10 item 4 (headed-mark2 M7), mutant "Continue looks only at the prompt": Claude prints while its Stop hooks run, so the fresh session reads busy ("The session is
  /// still printing.") all through its kickoff's 330 s hook, never at its prompt. Continue still waits, and its 5 minutes run from the first look that found the hook: each tick
  /// whose scan lists one of the CLI's own looks again. At 5:00 the banner says why, with nothing typed. Live, the words never showed: no look came until the hook had ended.
  func testTheWordsShowWhileTheFreshSessionPrintsThroughItsHook() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueStopPhaseScans([[], [hook], [hook], [hook], []])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.pendingContinue?.generation, successor)
    let printing = RotationInputState.busy("The session is still printing.")

    fixture.clock.advance(by: RotationCoordinator.continueHoldWordsAfter - 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: printing, cliHelpers: [hook]))
    XCTAssertNil(latest(fixture)?.continueHoldWords, "words before 5 minutes")

    fixture.clock.advance(by: 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: printing, cliHelpers: [hook]))
    XCTAssertEqual(latest(fixture)?.continueHoldWords, "Your CLI is still running node. Corc sends Continue once it ends.")
    XCTAssertEqual(latest(fixture)?.continueHeldBy, [hook])
    await expectEqual(await fixture.log.contains("write#2"), false, "Continue went into the Stop phase")

    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the held Continue never went in")
    XCTAssertNil(latest(fixture)?.continueHoldWords, "the words stayed")
  }

  /// ⟲ lane-mark9 item 5, mutant "by pid alone": the fresh session's hook holds Continue for 4 minutes and ends, and the next hook gets its pid again, with a new start time. That is
  /// another process: a minute later the banner still says nothing, though the pid has held Continue for 5 minutes.
  func testAReusedPidStartsItsOwnHoldTime() async throws {
    let fixture = try await RotationFixture.make()
    let first = ProtectedOperation(kind: .process, name: "node", pid: 95_001, parent: root, cliOwn: .hook, startMicroseconds: 1_000_000)
    let reused = ProtectedOperation(kind: .process, name: "node", pid: 95_001, parent: root, cliOwn: .hook, startMicroseconds: 241_000_000)
    await fixture.control.queueStopPhaseScans([[], [first], [reused], [reused]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")

    fixture.clock.advance(by: 240)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    fixture.clock.advance(by: RotationCoordinator.continueHoldWordsAfter - 240 + 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))

    XCTAssertNil(latest(fixture)?.continueHoldWords, "the reused pid took the first hook's time")
    await expectEqual(await fixture.log.contains("write#2"), false, "Continue went into the Stop phase")
  }

  // MARK: lane-mark13 item 3: Continue under load

  /// The run's own Continue try meets a stuck look, so Continue is held; then that look answers clear and ends, with the fresh session not yet read at its prompt.
  private func rotateWithContinueHeld(_ fixture: RotationFixture) async throws {
    let first = Beacon()
    await fixture.control.setStopPhaseGate((generation: 2, gate: first))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.pendingContinue?.generation, successor)
    await expectEqual(await fixture.log.count(prefix: "write#2"), 0, "Continue went on a look that couldn't read")
    first.signal()
    for _ in 0..<500 {
      guard await !fixture.coordinator.continueLooks.isEmpty else { break }
      try await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  /// A look of the fresh session that answers `answer` after `seconds` of real time, from now.
  private func slowLook(_ fixture: RotationFixture, seconds: Double, answer: [ProtectedOperation] = []) async {
    let gate = Beacon()
    await fixture.control.queueStopPhaseScans([answer])
    await fixture.control.setStopPhaseGate((generation: 2, gate: gate))
    Task {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      gate.signal()
    }
  }

  /// ⟲ review-mark4 P3 (Claude's plain path), mutant "a late look writes nothing": every look takes 0.4 s, past the tick's 0.25 s inline wait, and finds the Stop phase clear.
  /// The first at-prompt tick's late answer sends Continue: one write in 8 ticks. Before, Continue never went, with no words. Control: a tick whose look answers at once sends
  /// nothing more, as Continue went.
  func testContinueGoesWhenEveryLookAnswersAfterItsTick() async throws {
    let fixture = try await RotationFixture.make()
    try await rotateWithContinueHeld(fixture)

    for _ in 0..<8 {
      await slowLook(fixture, seconds: 0.4)
      await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
      // The tick's late answer lands; the next tick comes about a second after this one, as the App's do.
      try await Task.sleep(nanoseconds: 700_000_000)
    }
    await fixture.control.setStopPhaseGate(nil)
    let looks = await fixture.control.stopPhaseAgents.filter { $0.generation == successor }.count
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "Continue never went in 8 at-prompt ticks whose looks each took 0.4 s (\(looks) looks)")
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "a second Continue")
  }

  /// ⟲ Mutant "a late answer writes anywhere": a late look writes only what the tick's own would have. One that answers clear while the fresh session's newest reading is busy
  /// writes nothing (Continue never goes into a busy pane), and one that finds a hook while it is at its prompt writes nothing either. The next at-prompt tick with a clear look
  /// sends it.
  func testALateLookWritesOnlyAtThePromptAndOnlyWhenClear() async throws {
    let fixture = try await RotationFixture.make()
    try await rotateWithContinueHeld(fixture)
    let printing = RotationInputState.busy("The session is still printing.")

    await slowLook(fixture, seconds: 0.4)
    await fixture.coordinator.observe(fixture.observation(successor, input: printing, cliHelpers: [hook]))
    try await Task.sleep(nanoseconds: 700_000_000)
    await expectEqual(await fixture.log.count(prefix: "write#2"), 0, "a late clear look wrote Continue into a busy pane")

    await slowLook(fixture, seconds: 0.4, answer: [hook])
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    try await Task.sleep(nanoseconds: 700_000_000)
    await expectEqual(await fixture.log.count(prefix: "write#2"), 0, "a late look that found a hook wrote Continue into the Stop phase")

    await fixture.control.setStopPhaseGate(nil)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the held Continue never went in")
  }

  /// ⟲ Mutant "a look's answer is the tick's and the late path's both": a look that answers within its tick's wait is that tick's alone. Its task also reports it to
  /// `continueLookEnded`, and with the fresh session at its prompt both wrote Continue in one tick (CodexGoalCompactsTests caught it once: "held, not spent"). Here every write is
  /// held, so Continue stays pending, and each at-prompt tick writes it once, 40 ticks in a row.
  func testATickWhoseLookAnswersInTimeWritesContinueOnce() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.held("Type into Codex sessions is off in Settings ▸ Automation."))
    await fixture.control.queueWriteOutcomes([.recorded])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.coordinator.pendingContinue?.generation, successor)
    var before = await fixture.log.count(prefix: "write#2")
    for tick in 0..<40 {
      await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
      try await Task.sleep(nanoseconds: 10_000_000)
      let after = await fixture.log.count(prefix: "write#2")
      XCTAssertEqual(after, before + 1, "tick \(tick) wrote Continue \(after - before) times")
      before = after
    }
  }

  /// ⟲ Mutant "a look in flight holds forever": the fresh session's look never answers (a read that hangs). Until `processReadDeadline` has passed, no tick looks again; then the
  /// next one does, its look answers clear at once, and Continue goes. The stuck look's own late answer counts for nothing.
  func testALookThatNeverAnswersGivesWayAfterTheReadDeadline() async throws {
    let fixture = try await RotationFixture.make()
    let stuck = Beacon()
    await fixture.control.setStopPhaseGate((generation: 2, gate: stuck))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    func looks() async -> Int { await fixture.control.stopPhaseAgents.filter { $0.generation == successor }.count }
    let before = await looks()

    fixture.clock.advance(by: RotationCoordinator.processReadDeadline - 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await looks(), before, "a tick looked again while the look was in flight")
    await expectEqual(await fixture.log.count(prefix: "write#2"), 0)

    await fixture.control.setStopPhaseGate(nil)
    fixture.clock.advance(by: 1)
    await fixture.coordinator.observe(fixture.observation(successor, input: .atPrompt))
    await expectEqual(await looks(), before + 1, "no tick looked again after the read deadline")
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "Continue never went after the stuck look")

    stuck.signal()
    try await Task.sleep(nanoseconds: 100_000_000)
    await expectEqual(await fixture.log.count(prefix: "write#2"), 1, "the stuck look's late answer wrote again")
  }
}
