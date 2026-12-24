import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// lane-mark15 item 2 (review-mark5 R8 F2, #17): the agent's own `git` during the handoff holds as git, as lane-mark14 L1 made the CLI's own `git` hold. A late set of git alone
/// counts toward no retry hold, keeps the written handoff, and the run goes on by itself once git ends. A set with other late work keeps today's rule for that work.
final class GitAloneLateSetTests: XCTestCase {
  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
  private let git = ProtectedOperation(kind: .process, name: "git", pid: 7171)
  private let polls = Int(RotationCoordinator.gitWaitLimit / RotationCoordinator.gitLookPoll)

  /// One run at the mark that passed npm, whose last look for git finds `found` until the wait for git runs out.
  private func runUntilTheWaitForGitRunsOut(_ fixture: RotationFixture, found: [ProtectedOperation]) async -> RotationStatus? {
    let (clock, polls) = (fixture.clock, polls)
    await fixture.control.queueBackgroundScans([[build], [build], [build]] + Array(repeating: [build] + found, count: polls + 1))
    async let advances = clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: polls)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let ended = await fixture.runEnd()
    _ = await advances
    return ended
  }

  /// ⟲ Mutants "a git-only late set counts toward the retry hold" and "it drops the written handoff": two runs in a row go back for the agent's `git` at the last look. Each holds
  /// as git ("Waiting for git to finish.", no Rotate Anyway), never "Background processes keep starting… Click Try Again". Once git ends, the run goes on by itself with the
  /// handoff the agent wrote: one handoff turn in all.
  func testTheAgentsGitAtTheLastLookHoldsAsGitAndGoesOnByItself() async throws {
    let fixture = try await RotationFixture.make()

    let first = await runUntilTheWaitForGitRunsOut(fixture, found: [git])
    XCTAssertEqual(first?.wait, .backgroundProcesses([git]), "\(String(describing: first?.lastRollback))")
    let second = await runUntilTheWaitForGitRunsOut(fixture, found: [git])

    XCTAssertEqual(second?.wait, .backgroundProcesses([git]), "the second git-only rollback held until Try Again: \(String(describing: second?.wait))")
    XCTAssertEqual(second?.phase, .awaitingSafePoint)
    XCTAssertFalse(RotationWait.hasRotateAnyway([git]))
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a rollback for git dropped the written handoff")
    await expectEqual(await fixture.log.contains("end#1"), false)

    // git has ended: the run goes on by itself, with the handoff the agent wrote.
    await fixture.control.queueBackgroundScans(Array(repeating: [build], count: 4))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: [build]))
    let rotated = await fixture.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated, "\(String(describing: rotated?.lastRollback))")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 1, "a second handoff turn")
  }

  /// ⟲ lane-mark17 item 1 (headed-mark8 R5), mutant "hasRotateAnyway reads the raw set": a shell whose only child is git is a hold of git alone, as the banner shows it.
  func testAShellRunningGitAloneOffersNoRotateAnyway() {
    let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 7_100, parent: 1)
    let child = ProtectedOperation(kind: .process, name: "git", pid: 7_101, parent: 7_100)
    XCTAssertFalse(RotationWait.hasRotateAnyway([shell, child]))
    XCTAssertTrue(RotationWait.hasRotateAnyway([shell, child, ProtectedOperation(kind: .process, name: "sleep", pid: 7_102, parent: 1)]))
  }

  /// One try below the mark (RetryBoundTests' shape): `found` is in both of the cutover's looks, and gone again at the next observation. nil when no run started.
  private func tryWithLateWork(_ fixture: RotationFixture, _ found: [ProtectedOperation], _ observation: RotationObservation) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans([found, found])
    let seen = await fixture.coordinator.observe(observation)
    guard seen.wait == nil, seen.phase != .nominal else { return nil }
    _ = await fixture.clock.advanceWhenSleeping(by: ProtectedOperation.heldAfter)
    return await fixture.runEnd()
  }

  /// ⟲ The same mutant at the cutover's looks (`holdOrWait`): the agent's `git` born in the handoff turn, twice in a row, holds as git each time and never pauses for Try Again.
  func testAGitAloneBornInTheHandoffHoldsAsGitEachTime() async throws {
    let fixture = try await RotationFixture.make()
    let first = await tryWithLateWork(fixture, [git], fixture.observation(fraction: 0.10, owner: .rotateNow))
    XCTAssertEqual(first?.wait, .backgroundProcesses([git]), "\(String(describing: first?.lastRollback))")

    let second = await tryWithLateWork(fixture, [git], fixture.observation(fraction: 0.10))

    XCTAssertEqual(second?.phase, .awaitingSafePoint, "\(String(describing: second?.wait))")
    XCTAssertEqual(second?.wait, .backgroundProcesses([git]))
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0, "a rollback for git alone counted toward the retry hold")
  }

  /// Control: a late set of git with other late work keeps today's rule for that work. The second such rollback in a row holds until Try Again.
  func testALateSetWithOtherWorkKeepsTheRetryHold() async throws {
    let fixture = try await RotationFixture.make()
    let worker = { (round: Int) in ProtectedOperation(kind: .process, name: "worker", pid: Int32(7_000 + round)) }
    _ = await tryWithLateWork(fixture, [worker(1), git], fixture.observation(fraction: 0.10, owner: .rotateNow))

    let second = await tryWithLateWork(fixture, [worker(2), git], fixture.observation(fraction: 0.10))

    XCTAssertEqual(second?.phase, .pending, "\(String(describing: second?.wait))")
    guard case .processesKeepStarting(let named)? = second?.wait else {
      return XCTFail("the second mixed rollback did not hold: \(String(describing: second?.wait))")
    }
    XCTAssertTrue(named.contains(worker(2)), "\(named)")
  }
}
