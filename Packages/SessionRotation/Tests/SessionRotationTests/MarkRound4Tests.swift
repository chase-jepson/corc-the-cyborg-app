import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark4 items 4 and 5 (review-holds round 4): an owner's click at the mark retries a bounded number of times, and the mark's last look holds a late process only once two looks
/// `heldAfter` apart saw it, as every other look does (N3).
final class MarkRound4Tests: XCTestCase {
  private let late = ProtectedOperation(kind: .process, name: "server", pid: 6_161)
  private let mine = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)

  // MARK: Item 4: a click at the mark

  /// ⟲ Mutant "a click at the mark is never paused" (R4c). Rotate Now at the mark while processes keep starting: after 2 rollbacks in a row the mark passes the pause and the click goes,
  /// as lane-holds4's P11 pinned. After 3 it pauses with Try Again, as the automatic path does at its hourly cap: an owner's run is under no cap, and each try costs a handoff turn.
  func testAClickAtTheMarkPausesAfterThreeRollbacksInARow() async throws {
    let fixture = try await RotationFixture.make()
    for (count, isPaused) in [(2, false), (3, true), (5, true), (50, true)] {
      let guards = RotationGuards(goalRollbacks: count, ownHoldWords: .processesKeepStarting([late]))
      let decided = RotationTriggerPolicy().decide(
        PolicyInput(
          observation: fixture.observation(fraction: 0.95, protected: [late]), guards: guards, request: mine, now: fixture.clock.now(),
          activeAccount: RotationFixture.account))
      if isPaused {
        XCTAssertEqual(decided, .waiting(phase: .pending, plan: mine, wait: .processesKeepStarting([late]), isForced: false), "\(count)")
      } else {
        guard case .start = decided else { return XCTFail("\(count): \(decided)") }
      }
    }
  }

  /// ⟲ The same, through the coordinator: Rotate Now at the mark, and each try's handoff turn starts a worker that outlives the run's one wait. The first two rollbacks go on by
  /// themselves, the second past its pause (P11). After the third the click waits on the Try Again banner, and Try Again lets it go again.
  func testAClickAtTheMarkPausesAfterItsThirdRollbackAndTryAgainGoes() async throws {
    let fixture = try await RotationFixture.make()
    func born(_ round: Int) -> ProtectedOperation { ProtectedOperation(kind: .process, name: "worker", pid: Int32(7_000 + round)) }
    let waits = Int(RotationCoordinator.lateWaitLimit / ProtectedOperation.heldAfter) + 1
    var running: [ProtectedOperation] = []
    for round in 1...3 {
      await fixture.control.queueBackgroundScans(Array(repeating: running + [born(round)], count: waits + 5))
      async let advanced = fixture.clock.advanceEachWait(by: ProtectedOperation.heldAfter, times: waits)
      let seen = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: round == 1 ? .rotateNow : nil, protected: running))
      XCTAssertNil(seen.wait, "try \(round) never started: \(String(describing: seen.wait))")
      let ended = await fixture.runEnd()
      let made = await advanced
      XCTAssertEqual(made, waits, "try \(round)")
      await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted([born(round)]), "try \(round): \(String(describing: ended?.wait))")
      running.append(born(round))
    }

    let paused = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: running))
    XCTAssertEqual(paused.wait, .processesKeepStarting([born(3)]))
    XCTAssertEqual(paused.phase, .pending)
    await expectEqual(await fixture.log.count(prefix: "write#1"), 3, "a fourth handoff request with no click")

    await fixture.coordinator.command(.tryAgain)
    await fixture.control.queueBackgroundScans(Array(repeating: running, count: 8))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: running))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 4)
  }

  // MARK: Item 5: the last look holds on two looks

  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4_242, parent: 100)
  private let lateAtKickoff = ProtectedOperation(kind: .process, name: "node", pid: 5_001, parent: 100)
  private let short = ProtectedOperation(kind: .process, name: "node", pid: 5_002, parent: 100)

  /// A run at the mark that passed npm and spent its whole one wait on a late process at the kickoff's look, which ended just in time; then `lastLooks` at the switch, with
  /// `gitWaits` waits between them.
  private func runAtTheMark(_ fixture: RotationFixture, lastLooks: [[ProtectedOperation]], gitWaits: Int) async -> RotationStatus? {
    let heldAtKickoff = Int(RotationCoordinator.lateWaitLimit / ProtectedOperation.heldAfter) + 1
    let kickoff = Array(repeating: [build, lateAtKickoff], count: heldAtKickoff) + [[build]]
    await fixture.control.queueBackgroundScans(kickoff + [[build], [build]] + lastLooks + Array(repeating: [build], count: 3))
    let clock = fixture.clock
    async let advances: (Int, Int) = {
      let late = await clock.advanceEachWait(by: ProtectedOperation.heldAfter, times: heldAtKickoff)
      let git = await clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: gitWaits)
      return (late, git)
    }()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd(within: 30)
    let made = await advances
    XCTAssertEqual(made.0, heldAtKickoff, "the kickoff's look never spent the run's one wait")
    XCTAssertEqual(made.1, gitWaits)
    return ended
  }

  /// ⟲ Mutant "the late look holds on one sighting" (lane-mark4 item 5). The last look before the switch catches a short child once, past the run's one wait, and the next look finds
  /// it gone: no rollback after the launch. The run rotates and stops what it passed.
  func testAShortChildCaughtOnceAtTheLastLookCostsNoRollback() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await runAtTheMark(fixture, lastLooks: [[build, short], [build]], gitWaits: 1)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.lastRollback))")
    XCTAssertNil(ended?.lastRollback)
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
  }

  /// ⟲ Two looks `heldAfter` apart still hold it: past the run's one wait, the run goes back to its banner, which names it, and nothing ends.
  func testALateChildSeenOnTwoLooksStillHolds() async throws {
    let fixture = try await RotationFixture.make()

    let ended = await runAtTheMark(fixture, lastLooks: [[build, short], [build, short], [build, short]], gitWaits: 2)

    XCTAssertEqual(ended?.wait, .backgroundProcesses([short]))
    await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted([short]))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }
}
