import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark9 item 4 (review-mark3 F4): each of the CLI's own processes, a hook or one from between turns, gets its own wait: 5 minutes from the first look of the run that found it,
/// by pid and start time. One 5-minute budget for the whole run started at the first look that found anything and spanned the Stop phase, the handoff turn and the wait before the
/// launch, so with the owner's Stop hook at every turn's end, a hook of a little over 2 minutes rolled the first try back. A chain of hooks still can't hold a run for ever: all of a
/// run's waits for them stop at 15 minutes, then the run goes back named, ending nothing.
final class EachHookWaitTests: XCTestCase {
  private let root: Int32 = 92_000

  private func hook(_ pid: Int32, _ name: String = "node") -> ProtectedOperation {
    ProtectedOperation(kind: .process, name: name, pid: pid, parent: root, cliOwn: .hook, startMicroseconds: UInt64(pid) * 1_000)
  }

  /// One run below the mark: the Stop-phase looks answer `stopPhase` in order, the helper looks `helpers`, then none. The clock moves on one `helperLookPoll` at each of `waits` waits.
  private func run(
    _ fixture: RotationFixture, stopPhase: [[ProtectedOperation]] = [], helpers: [[ProtectedOperation]], waits: Int
  ) async -> (ended: RotationStatus?, took: Int, seconds: TimeInterval) {
    await fixture.control.queueStopPhaseScans(stopPhase)
    await fixture.control.queueHelperScans(helpers)
    let clock = fixture.clock
    let started = clock.now()
    async let made = clock.advanceEachWait(by: RotationCoordinator.helperLookPoll, times: waits)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.85))
    let ended = await fixture.runEnd()
    let took = await made
    return (ended, took, clock.now().timeIntervalSince(started))
  }

  /// ⟲ review-mark3 P3, mutant "one budget for the run": the owner's Stop hook takes 160 s at every turn's end, well inside the 5 minutes a hook is promised. At the safe point the
  /// last turn's copy (hookA) still runs: the run waits 160 s before it types the request. The handoff turn's own copy (hookB) runs 160 s before the launch. The run waits for both
  /// and rotates. As built before, hookB had what was left of hookA's budget, 140 s, and the run went back at 300 s, a handoff turn spent.
  func testEachStopHookGetsItsOwnWait() async throws {
    let fixture = try await RotationFixture.make()

    let ran = await run(fixture, stopPhase: Array(repeating: [hook(93_001)], count: 160) + [[]], helpers: Array(repeating: [hook(93_002)], count: 160) + [[]], waits: 320)

    let note = "took \(ran.took) waits, \(ran.seconds) s; rollback \(String(describing: ran.ended?.lastRollback))"
    XCTAssertEqual(ran.ended?.phase, .rotated, note)
    XCTAssertNil(ran.ended?.lastRollback, note)
    XCTAssertEqual(ran.took, 320, note)
  }

  /// ⟲ Mutant "one budget for the run": three 4-minute hooks in a row, one in the Stop phase, one before the launch, one at the switch. Each ends inside its own 5 minutes: the run waits
  /// 12 minutes in all and rotates, and nothing is ended before its time.
  func testAChainOfThreeFourMinuteHooksRotates() async throws {
    let fixture = try await RotationFixture.make()
    let fourMinutes = 240

    let ran = await run(
      fixture, stopPhase: Array(repeating: [hook(93_011)], count: fourMinutes) + [[]],
      helpers: Array(repeating: [hook(93_012)], count: fourMinutes) + [[]] + Array(repeating: [hook(93_013, "terminal-notifier")], count: fourMinutes) + [[]],
      waits: 3 * fourMinutes)

    let note = "took \(ran.took) waits, \(ran.seconds) s; rollback \(String(describing: ran.ended?.lastRollback))"
    XCTAssertEqual(ran.ended?.phase, .rotated, note)
    XCTAssertNil(ran.ended?.lastRollback, note)
    XCTAssertEqual(ran.seconds, 720, accuracy: 0.001, note)
    await expectEqual(await fixture.control.stopPhaseLooks, fourMinutes + 2, "one more look before the Continue: \(note)")
  }

  /// ⟲ Mutant "no bound for the run": a chain of 4-minute hooks that never stops (the Stop phase, then two before the launch, then one at the switch that never ends). Each is inside its
  /// own 5 minutes when the run's waits reach 15 minutes: the run goes back named with the one that still runs, and nothing ends.
  func testAChainPastFifteenMinutesGoesBackNamed() async throws {
    let fixture = try await RotationFixture.make()
    let fourMinutes = 240
    let last = hook(93_024, "terminal-notifier")

    let ran = await run(
      fixture, stopPhase: Array(repeating: [hook(93_021)], count: fourMinutes) + [[]],
      helpers: Array(repeating: [hook(93_022)], count: fourMinutes) + Array(repeating: [hook(93_023)], count: fourMinutes) + [[]]
        + Array(repeating: [last], count: 400),
      waits: 900)

    let note = "took \(ran.took) waits, \(ran.seconds) s"
    XCTAssertEqual(ran.ended?.phase, .awaitingSafePoint, note)
    await expectEqual(await fixture.coordinator.lastRollback, .cliHelpersStillRunning([last]), note)
    XCTAssertEqual(ran.ended?.wait, .cliHelpersRunning([last]), note)
    XCTAssertEqual(ran.seconds, RotationCoordinator.cliOwnRunWaitLimit, accuracy: 0.001, note)
    XCTAssertEqual(RotationCoordinator.cliOwnRunWaitLimit, 15 * 60)
    await expectEqual(await fixture.log.contains("end#1"), false, note)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false, note)
  }

  /// ⟲ lane-mark9 item 5, mutant "by pid alone": a hook of 4 minutes ends, and the next hook gets its pid again, with a new start time. That is another process: it gets its own
  /// 5 minutes, ends at 4, and the run rotates. Keyed by pid alone, the second would have had one minute left, and the run would have gone back at 5 minutes.
  func testAReusedPidGetsItsOwnWait() async throws {
    let fixture = try await RotationFixture.make()
    let first = ProtectedOperation(kind: .process, name: "node", pid: 93_031, parent: root, cliOwn: .hook, startMicroseconds: 1_000_000)
    let reused = ProtectedOperation(kind: .process, name: "node", pid: 93_031, parent: root, cliOwn: .hook, startMicroseconds: 241_000_000)
    XCTAssertEqual(first, reused, "one pid and name: the same operation to every list")
    XCTAssertNotEqual(first.identity, reused.identity)

    let ran = await run(fixture, helpers: Array(repeating: [first], count: 240) + Array(repeating: [reused], count: 240) + [[]], waits: 480)

    let note = "took \(ran.took) waits, \(ran.seconds) s; rollback \(String(describing: ran.ended?.lastRollback))"
    XCTAssertEqual(ran.ended?.phase, .rotated, note)
    XCTAssertNil(ran.ended?.lastRollback, note)
    XCTAssertEqual(ran.seconds, 480, accuracy: 0.001, note)
  }
}
