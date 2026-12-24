import struct AgentSignalsCore.SessionDependents
import enum AgentSignalsCore.CodexSubAgentDoubt
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// A rotation goes on after 30 quiet minutes when Corc can't tell whether a Codex sub-agent ended (Chase, 2026-11-05: "Let go after 30 quiet min"). The pane says when (`CodexSubAgentQuietTests`). Here: a run that
/// starts on it, whose own handoff turn is activity and brings the doubt back, must not stop on that. And it says so.
final class SubAgentDoubtLetGoTests: XCTestCase {
  private let oneDoubt = SessionDependents(unclearSubAgents: 1)

  private func letGo(_ fixture: RotationFixture, doubts: Int = 1) -> RotationObservation {
    fixture.observation(fraction: 0.80, input: .atPrompt, subAgentDoubtsLetGo: doubts)
  }

  /// ⟲ Mutants "the handoff turn brings it back", "the request holds on it": the doubt back at the last look doesn't stop the run, the request goes over it, and the Done banner says so.
  func testARunThatStartsOnItGoesOnPastTheDoubtItsOwnTurnBringsBack() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueDependents([oneDoubt, oneDoubt])
    await fixture.coordinator.observe(letGo(fixture))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.launchNote, CodexSubAgentDoubt.wentOn)
    await expectEqual(await fixture.control.doubtPasses, 1, "the request's own verdict")
    await expectEqual(await fixture.log.contains("end#1"), true)
  }

  /// ⟲ Mutant "more doubts pass too": a second sub-agent Corc can't tell of, since the run began, is new. It goes back to the banner.
  func testMoreDoubtsThanItLetGoOfStillStop() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueDependents([SessionDependents(unclearSubAgents: 2)])
    await fixture.coordinator.observe(letGo(fixture))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.wait, .subAgentsRunning(SessionDependents(unclearSubAgents: 2)))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  /// ⟲ Mutant "a run passes a known one": a sub-agent that runs at the last look is never passed.
  func testASubAgentThatRunsStillStops() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let running = SessionDependents(subAgents: 1, unclearSubAgents: 1)
    await fixture.control.queueDependents([running])
    await fixture.coordinator.observe(letGo(fixture))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.wait, .subAgentsRunning(SessionDependents(subAgents: 1)))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  /// ⟲ Mutant "the pass outlives its run": it goes with the run. New activity holds the doubt again, and the next run isn't past it unless quiet came again.
  func testThePassEndsWithItsRun() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.launcher.setFailure("no launch")
    await fixture.coordinator.observe(letGo(fixture))
    let rolled = await fixture.runEnd()
    XCTAssertEqual(rolled?.phase, .rolledBack)
    await expectNil(await fixture.coordinator.episode.overriddenDependents)
    XCTAssertNil(rolled?.launchNote, "nothing went on")
    await expectEqual(await fixture.control.doubtPasses, 1)

    await fixture.launcher.setFailure(nil)
    await fixture.coordinator.command(.tryAgain)
    await fixture.control.queueDependents([oneDoubt])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
    let next = await fixture.runEnd()
    XCTAssertEqual(next?.wait, .subAgentsRunning(oneDoubt), "held again")
    await expectEqual(await fixture.control.doubtPasses, 1, "no new pass")
  }

  /// ⟲ A plain run says nothing new, and a doubt at its last look stops it, as before.
  func testAPlainRunDoesNotChange() async throws {
    let plain = try await RotationFixture.make(account: .codexPersonal)
    await plain.coordinator.observe(plain.observation(fraction: 0.80))
    let done = await plain.runEnd()
    XCTAssertEqual(done?.phase, .rotated)
    XCTAssertNil(done?.launchNote)
    await expectEqual(await plain.control.doubtPasses, 0)

    let held = try await RotationFixture.make(account: .codexPersonal)
    await held.control.queueDependents([oneDoubt])
    await held.coordinator.observe(held.observation(fraction: 0.80))
    let ended = await held.runEnd()
    XCTAssertEqual(ended?.wait, .subAgentsRunning(oneDoubt))
  }

  /// A word the fresh session keeps goes first: Corc went on is the last thing it says.
  func testTheNoteFollowsWhatDidNotCarry() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    fixture.turnEnds.setHandoff(.handoff(status: "waiting"))
    await fixture.coordinator.observe(letGo(fixture))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.launchNote, "\(RotationCoordinator.waitingForOwner) \(CodexSubAgentDoubt.wentOn)")
  }

  // MARK: The pause for a doubt that keeps starting

  private func decide(_ fixture: RotationFixture, guards: RotationGuards, doubts: Int, request: RotationPlan? = nil) -> PolicyDecision {
    RotationTriggerPolicy().decide(
      PolicyInput(observation: fixture.observation(fraction: 0.80, subAgentDoubtsLetGo: doubts), guards: guards, request: request, now: fixture.clock.now()))
  }

  /// ⟲ Mutant "the pause outlives the quiet": "Click Try Again when it has" would stall a night. After 30 quiet minutes it goes on, on the automatic path and for a click alike. Not a moment before, and not over any other hold.
  func testThePauseForADoubtEndsAfterTheQuiet() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let plan = RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic)
    let mine = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    let paused = RotationGuards(goalRollbacks: 2, ownHoldWords: .dependentsKeepStarting(oneDoubt))
    XCTAssertEqual(decide(fixture, guards: paused, doubts: 0), .waiting(phase: .pending, plan: plan, wait: .dependentsKeepStarting(oneDoubt), isForced: false))
    XCTAssertEqual(decide(fixture, guards: paused, doubts: 1), .start(plan, isForced: false))
    XCTAssertEqual(decide(fixture, guards: paused, doubts: 1, request: mine), .start(mine, isForced: false))

    let known = SessionDependents(subAgents: 1, unclearSubAgents: 1)
    let runs = RotationGuards(goalRollbacks: 2, ownHoldWords: .dependentsKeepStarting(known))
    XCTAssertEqual(decide(fixture, guards: runs, doubts: 1), .waiting(phase: .pending, plan: plan, wait: .dependentsKeepStarting(known), isForced: false))
    let goal = RotationGuards(goalRollbacks: 2)
    XCTAssertEqual(decide(fixture, guards: goal, doubts: 1), .waiting(phase: .pending, plan: plan, wait: .goalKeepsWorking, isForced: false))
  }
}
