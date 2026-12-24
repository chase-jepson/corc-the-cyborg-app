import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Chase's G3 (2026-11-01): a goal-driven Codex session near a full context lets Codex compact itself, with no rotation and no Try Again, and
/// the pane notes it. A session that goes back to no goal rotates as normal.
final class CodexGoalCompactsTests: XCTestCase {
  private func driven(_ fixture: RotationFixture, fraction: Double? = 0.95, work: GenerationWork = .none, input: RotationInputState = .atPrompt) -> RotationObservation {
    observation(fixture, fraction: fraction, work: work, input: input, isGoalDriven: true)
  }

  private func observation(
    _ fixture: RotationFixture, fraction: Double? = 0.95, work: GenerationWork = .none, input: RotationInputState = .atPrompt,
    isGoalDriven: Bool = false, settings: RotationTrigger = RotationFixture.immediate, owner: OwnerCommand? = nil
  ) -> RotationObservation {
    let plain = fixture.observation(fraction: fraction, input: input, owner: owner, settings: settings, work: work)
    return RotationObservation(
      agent: plain.agent, reading: plain.reading, work: plain.work, input: plain.input, protectedOperations: plain.protectedOperations,
      owner: plain.owner, usagePressure: plain.usagePressure, settings: plain.settings, isOptedOut: plain.isOptedOut,
      dependents: plain.dependents, carried: plain.carried, isGoalDriven: isGoalDriven)
  }

  /// ⟲ Mutant: a goal session rotating. At every context trigger the policy leaves it to Codex: nothing typed, and the status says so.
  func testAGoalDrivenSessionNearFullDoesNotRotate() async throws {
    let fixture = try await RotationFixture.make()
    for sample in [
      driven(fixture, fraction: 0.71), driven(fixture, fraction: 0.95),
      driven(fixture, fraction: nil, work: GenerationWork(turns: 90, workingTime: 0, compacted: false)),
      driven(fixture, fraction: nil, work: GenerationWork(turns: 1, workingTime: 0, compacted: true)),
    ] {
      let status = await fixture.coordinator.observe(sample)
      XCTAssertEqual(status.phase, .nominal)
      XCTAssertNil(status.wait)
      XCTAssertTrue(status.isGoalCompacting)
    }
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 0)
  }

  /// With nothing due, a goal's session says nothing.
  func testAGoalWithNothingDueSaysNothing() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.coordinator.observe(driven(fixture, fraction: 0.10))
    XCTAssertEqual(status, RotationStatus.nominal)
  }

  /// ⟲ It goes back to no goal, and a compaction counted (one made after the goal: the fold counts no other): it rotates as normal.
  func testASessionWithNoGoalLeftRotatesAsNormal() async throws {
    let fixture = try await RotationFixture.make()
    let compacted = GenerationWork(turns: 3, workingTime: 0, compacted: true)
    await fixture.coordinator.observe(driven(fixture, fraction: nil, work: compacted))
    await fixture.coordinator.observe(observation(fixture, fraction: nil, work: compacted))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    XCTAssertEqual(status?.isGoalCompacting, false)
    let writes = await fixture.control.writes.count
    XCTAssertGreaterThan(writes, 0)
  }

  /// ⟲ `goalKeepsWorking` no longer waits for Try Again here (G3): the rollbacks a goal caused end with the note, and once the goal is over the rotation
  /// goes by itself. Mutant: the count not cleared: "Click Try Again when the goal is done" stands.
  func testAGoalsRollbacksNeverLeaveATryAgain() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning, .turnRunning])
    await fixture.coordinator.observe(observation(fixture))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(observation(fixture))
    let second = await fixture.runEnd()
    XCTAssertEqual(second?.wait, .goalKeepsWorking, "the setup: two rollbacks")

    // No live reading: Codex just compacted, and its meter shows no number for a turn.
    let note = await fixture.coordinator.observe(driven(fixture, fraction: nil, work: GenerationWork(turns: 3, workingTime: 0, compacted: true)))
    XCTAssertNil(note.wait)
    XCTAssertTrue(note.isGoalCompacting)

    let over = await fixture.coordinator.observe(observation(fixture))
    XCTAssertNotEqual(over.wait, .goalKeepsWorking)
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// ⟲ Q115 stands: a goal doesn't hide a full context, which asks; and the note isn't shown.
  func testAFullContextStillAsksInAGoal() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.coordinator.observe(driven(fixture, fraction: nil, input: .contextExhausted))
    XCTAssertEqual(status.phase, .pending)
    XCTAssertEqual(status.wait, .askFirst)
    XCTAssertTrue(status.isContextFull)
    XCTAssertFalse(status.isGoalCompacting)
  }

  /// The owner's own Rotate Now goes, goal or no goal.
  func testTheOwnersRotateNowStillGoes() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.command(.rotateNow)
    await fixture.coordinator.observe(driven(fixture))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
  }

  /// With Rotation Off there's nothing it would do instead of compacting: no note.
  func testRotationOffShowsNoNote() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.coordinator.observe(
      observation(fixture, isGoalDriven: true, settings: RotationTrigger(minimumNotice: 0, mode: .off)))
    XCTAssertEqual(status, RotationStatus.nominal)
  }

  // MARK: The kill switch

  /// ⟲ A15, mutant: the kill switch not stopping Continue. It goes off between the handoff request and Continue: the cutover is done, and the injector holds
  /// the write. Continue waits for its next at-prompt and goes once typing is on again.
  func testTheKillSwitchHoldsContinueUntilItIsOnAgain() async throws {
    let fixture = try await RotationFixture.make()
    let off = "Type into Codex sessions is off in Settings ▸ Automation."
    await fixture.control.queueWriteOutcomes([.recorded, .held(off), .held(off)])
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second, "held, not spent")
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await expectNil(await fixture.coordinator.pendingContinue)
  }

  /// ⟲ The owner can type: his input drops the held Continue for good, and it never lands on top of his prompt.
  func testTheOwnerTypingDropsTheHeldContinue() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueWriteOutcomes([.recorded, .held("off")])
    await fixture.rotateFully()
    let before = await fixture.control.writes.count
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    await expectNil(await fixture.coordinator.pendingContinue)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    let after = await fixture.control.writes.count
    XCTAssertEqual(after, before)
  }

  /// ⟲ A write held at the request, before anything was typed: back to waiting, with the hold's words, and nothing launched.
  func testTheKillSwitchBeforeTheRequestTypesAndLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make()
    let off = "Type into Codex sessions is off in Settings ▸ Automation."
    await fixture.control.setWriteOutcome(.held(off))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.wait, .notAtPrompt(off))
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)
  }
}
