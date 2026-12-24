import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark10 item 7: Rotate Anyway passes what its banner named by identity (its kind, pid and start time), never by pid alone, and never git. A passed pid that a new process
/// reuses is another process: it holds again, and its banner names it. A passed process that execs into `git` keeps its pid and its start time, and holds as git always does.
final class RotateAnywayIdentityTests: XCTestCase {
  private let root: Int32 = 94_000
  private let working = RotationInputState.busy("Claude is working.")

  private func job(_ name: String = "npm", start: UInt64 = 1_000_000) -> ProtectedOperation {
    ProtectedOperation(kind: .process, name: name, pid: 94_242, parent: root, startMicroseconds: start)
  }

  /// Rotate Anyway on the banner that named `named`, below the mark.
  private func passed(_ named: ProtectedOperation, _ fixture: RotationFixture) async {
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: working, protected: [named]))
    XCTAssertEqual(held.wait, .backgroundProcesses([named]))
    await fixture.coordinator.command(.rotateAnyway)
    let passed = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: working, protected: [named]))
    XCTAssertEqual(passed.wait, .notAtPrompt("Claude is working."), "the click passed nothing")
  }

  /// ⟲ Mutant "the pass is by pid": a new process with the passed pid and a later start time holds the rotation again, and its banner names it.
  func testAPassedPidThatAnotherProcessReusesHoldsAgain() async throws {
    let fixture = try await RotationFixture.make()
    await passed(job(), fixture)

    let reused = job("node", start: 9_000_000)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, input: working, protected: [reused]))

    XCTAssertEqual(held.wait, .backgroundProcesses([reused]))
    XCTAssertEqual(ProtectedOperation.shown([reused]).first?.startMicroseconds, 9_000_000)
  }

  /// ⟲ Mutant "a passed process that became git still passes": the passed npm execs into `git`, same pid, same start time. It holds as git always does: Rotate Anyway never
  /// passes git. At the mark too.
  func testAPassedProcessThatExecsIntoGitHolds() async throws {
    for fraction in [0.85, 0.95] {
      let fixture = try await RotationFixture.make()
      await passed(job(), fixture)

      let git = job("git")
      let held = await fixture.coordinator.observe(fixture.observation(fraction: fraction, input: working, protected: [git]))

      XCTAssertEqual(held.wait, .backgroundProcesses([git]), "\(fraction)")
      XCTAssertFalse(RotationEpisode.none.overriding([git]).passes(git), "a click on git passes it")
    }
  }

  /// ⟲ The same at the run's own look before the switch: the passed npm ended, and a new process got its pid in the handoff turn. The run never passes it: it goes back to its
  /// banner, which names it, and nothing is ended.
  func testTheRunsLastLookNeverPassesAReusedPid() async throws {
    let fixture = try await RotationFixture.make()
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [job()]))
    XCTAssertEqual(held.wait, .backgroundProcesses([job()]))
    await fixture.coordinator.command(.rotateAnyway)
    let reused = job("node", start: 9_000_000)
    await fixture.control.queueBackgroundScans(Array(repeating: [reused], count: 8))
    let clock = fixture.clock
    async let advanced = clock.advanceEachWait(by: ProtectedOperation.heldAfter, times: 1)

    await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [job()]))
    _ = await fixture.runEnd()
    _ = await advanced

    await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted([reused]))
    await expectEqual(await fixture.log.contains("end#1"), false, "the old session ended with the reused pid")
  }
}
