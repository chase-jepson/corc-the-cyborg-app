import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-install S1 (Q114, provisional): a rotation retires the session's process, and its in-process
/// teammates, background sub-agents and scheduled tasks end with it. So while the session still has any, no
/// rotation starts that the owner did not ask for — and his own asks once, on the banner that names them. Rotate
/// Anyway passes what the banner named; more than that holds again, also at the last look before the cutover.
final class SubAgentsHoldTests: XCTestCase {
  private let two = SessionDependents(teammates: 1, subAgents: 1)
  private let target = RotationTarget(account: .codexPersonal, model: "gpt-6-sol")

  private func decision(
    _ fixture: RotationFixture, _ observation: RotationObservation, episode: RotationEpisode = .none,
    request: RotationPlan? = nil
  ) -> PolicyDecision {
    RotationTriggerPolicy().decide(
      PolicyInput(observation: observation, episode: episode, request: request, now: Date(timeIntervalSince1970: 1_800_000_000)))
  }

  private func heldWait(_ decision: PolicyDecision) -> (phase: RotationPhase, plan: RotationPlan, wait: RotationWait, isForced: Bool)? {
    guard case .waiting(let phase, let plan, let wait, let isForced) = decision else { return nil }
    return (phase, plan, wait, isForced)
  }

  // MARK: Every rotation the owner did not ask for holds

  /// ⟲ One hold per trigger kind: the pending and the forced context threshold, the token cap, the turn budget,
  /// a compaction, a usage move near the limit, and a limit handoff that ends the session. Each is due, and each
  /// waits on the banner that names what it would end. A full context asks first on every setting (Q115): the
  /// owner's Start Fresh Session then meets this banner (`testTheOwnersRotationAsksOnceAndRotateAnywayPasses`).
  func testEveryAutomaticTriggerHoldsWhileTheSessionHasSubAgents() async throws {
    let fixture = try await RotationFixture.make()
    let budget = RotationTrigger(budgetTurns: 5, minimumNotice: 0)
    let capped = RotationTrigger(tokenCap: 100_000, minimumNotice: 0)
    let triggers: [(String, RotationObservation, RotationReason, Bool)] = [
      ("pending", fixture.observation(fraction: 0.75, dependents: two), .context, false),
      ("forced", fixture.observation(fraction: 0.95, dependents: two), .context, true),
      ("token cap", fixture.observation(fraction: 0.20, settings: capped, dependents: two), .tokens, false),
      ("turn budget", fixture.observation(settings: budget, work: GenerationWork(turns: 9, workingTime: 0, compacted: false), dependents: two), .budget, false),
      ("compaction", fixture.observation(work: GenerationWork(turns: 1, workingTime: 0, compacted: true), dependents: two), .compaction, false),
      ("usage near", fixture.observation(usage: .near(target), dependents: two), .usageNear, false),
      ("usage limit", fixture.observation(input: .limitBlocked, usage: .limit(target), dependents: two), .usageLimit, true),
    ]
    for (name, observation, reason, isForced) in triggers {
      let held = try XCTUnwrap(heldWait(decision(fixture, observation)), name)
      XCTAssertEqual(held.phase, .pending, name)
      XCTAssertEqual(held.wait, .subAgentsRunning(two), name)
      XCTAssertEqual(held.plan.reason, reason, name)
      XCTAssertEqual(held.isForced, isForced, name)
      XCTAssertEqual(held.plan.initiator, .automatic, name)
    }
    let full = try XCTUnwrap(heldWait(decision(fixture, fixture.observation(input: .contextExhausted, dependents: two))))
    XCTAssertEqual(full.wait, .askFirst, "a full context asks first")
  }

  /// ⟲ With none, each of those starts or waits exactly as before; and a scheduled task alone holds like an agent.
  func testWithNoSubAgentsNothingChangesAndAScheduledTaskHoldsToo() async throws {
    let fixture = try await RotationFixture.make()
    XCTAssertEqual(
      decision(fixture, fixture.observation(fraction: 0.95)),
      .start(RotationPlan(reason: .context, origin: .agentWritten, target: nil, initiator: .automatic), isForced: true))
    XCTAssertEqual(
      decision(fixture, fixture.observation(input: .contextExhausted)),
      .waiting(
        phase: .pending, plan: RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .automatic),
        wait: .askFirst, isForced: true))
    XCTAssertEqual(decision(fixture, fixture.observation(fraction: 0.20, dependents: two)), .nominal, "nothing is due")

    let cron = SessionDependents(scheduledTasks: 1)
    XCTAssertEqual(heldWait(decision(fixture, fixture.observation(fraction: 0.95, dependents: cron)))?.wait, .subAgentsRunning(cron))
    let unread = SessionDependents(backgroundTasks: 1)
    XCTAssertEqual(heldWait(decision(fixture, fixture.observation(fraction: 0.95, dependents: unread)))?.wait, .subAgentsRunning(unread))
  }

  /// ⟲ Rotation Off and Ask first keep their own words: nothing starts on its own there anyway, and the owner's
  /// click is asked on the banner.
  func testOffAndAskFirstKeepTheirOwnHolds() async throws {
    let fixture = try await RotationFixture.make()
    let ask = RotationTrigger(minimumNotice: 0, mode: .askFirst)
    XCTAssertEqual(heldWait(decision(fixture, fixture.observation(fraction: 0.95, settings: ask, dependents: two)))?.wait, .askFirst)
    let off = RotationTrigger(minimumNotice: 0, mode: .off)
    XCTAssertEqual(decision(fixture, fixture.observation(fraction: 0.95, settings: off, dependents: two)), .nominal)
    XCTAssertEqual(
      heldWait(decision(fixture, fixture.observation(input: .contextExhausted, settings: off, dependents: two)))?.wait, .rotationOff)
  }

  // MARK: The owner's own rotation asks once

  /// ⟲ Rotate Now, Start Fresh Session and a Rotate To with sub-agents alive wait on the same banner — the
  /// confirm that names the count. Rotate Anyway passes them, once: the same count never asks again.
  func testTheOwnersRotationAsksOnceAndRotateAnywayPasses() async throws {
    let fixture = try await RotationFixture.make()
    let rotateNow = RotationPlan(reason: .owner, origin: .agentWritten, target: nil, initiator: .owner)
    let startFresh = RotationPlan(reason: .contextFull, origin: .commandOSBuilt, target: nil, initiator: .owner)
    let rotateTo = RotationPlan(reason: .owner, origin: .agentWritten, target: target, initiator: .owner)
    for plan in [rotateNow, startFresh, rotateTo] {
      let observation = fixture.observation(fraction: 0.10, dependents: two)
      XCTAssertEqual(
        decision(fixture, observation, request: plan),
        .waiting(phase: .pending, plan: plan, wait: .subAgentsRunning(two), isForced: false), "\(plan)")
      let passed = RotationEpisode.none.overriding(two)
      XCTAssertEqual(decision(fixture, observation, episode: passed, request: plan), .start(plan, isForced: false), "\(plan)")
      let fewer = fixture.observation(fraction: 0.10, dependents: SessionDependents(teammates: 1))
      XCTAssertEqual(decision(fixture, fewer, episode: passed, request: plan), .start(plan, isForced: false), "one ended")
      let more = fixture.observation(fraction: 0.10, dependents: SessionDependents(teammates: 2, subAgents: 1))
      XCTAssertEqual(
        heldWait(decision(fixture, more, episode: passed, request: plan))?.wait,
        .subAgentsRunning(SessionDependents(teammates: 2, subAgents: 1)), "one more than he passed asks again")
    }
  }

  /// ⟲ Through the coordinator: an automatic rotation waits on the banner and launches nothing; Rotate Anyway
  /// lets it run to the end; the last look reads the session again.
  func testRotateAnywayOnTheBannerLetsTheRotationRun() async throws {
    let fixture = try await RotationFixture.make()
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: two))
    XCTAssertEqual(held.phase, .pending)
    XCTAssertEqual(held.wait, .subAgentsRunning(two))
    XCTAssertTrue(held.isForced)
    await expectEqual(await fixture.launcher.requests.count, 0)
    let again = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: two))
    XCTAssertEqual(again.wait, .subAgentsRunning(two), "it holds for as long as they live")

    await fixture.control.queueDependents([two, two])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: .rotateAnyway, dependents: two))
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rotated)
    await expectEqual(await fixture.control.dependentLookCount, 2)
  }

  /// ⟲ Not Now on the banner: the owner's own request is dropped — he was asked, and said no — and an automatic
  /// rotation holds as after any Not Now.
  func testNotNowOnTheBannerDropsTheOwnersRequest() async throws {
    let fixture = try await RotationFixture.make()
    let asked = await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow, dependents: two))
    XCTAssertEqual(asked.wait, .subAgentsRunning(two))
    XCTAssertEqual(asked.reason, .owner)

    let declined = await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .notNow, dependents: two))
    XCTAssertEqual(declined.phase, .nominal)
    let later = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(later.phase, .nominal, "the request is gone: nothing starts once they have ended")
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  // MARK: Cancel and Not Now take the pass back (review-hold MUST)

  /// ⟲ The banner, Rotate Anyway, then the owner thinks again: Cancel. The pass goes with it. Below the forced
  /// mark the rotation is held as after any Cancel; at the forced mark — which Cancel does not hold — the banner
  /// asks again. Nothing is typed and nothing launches over his teammates.
  func testCancelAfterRotateAnywayTakesThePassBack() async throws {
    for command in [OwnerCommand.cancel, .notNow] {
      let fixture = try await RotationFixture.make()
      var status = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, dependents: two))
      XCTAssertEqual(status.wait, .subAgentsRunning(two), "the banner")
      await fixture.coordinator.command(.rotateAnyway)
      await fixture.coordinator.command(command)

      status = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, dependents: two))
      XCTAssertEqual(status.wait, .heldByOwner, "\(command): held below the forced mark")
      status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: two))
      XCTAssertEqual(status.wait, .subAgentsRunning(two), "\(command): the forced rotation asks again")
      XCTAssertEqual(status.phase, .pending)
      let writes = await fixture.control.writes.count
      XCTAssertEqual(writes, 0, "\(command): no handoff request was typed")
      await expectEqual(await fixture.launcher.requests.count, 0)
    }
  }

  /// ⟲ corc's ruling: the older pass follows. Rotate Anyway on the background-process banner, then Cancel or Not
  /// Now: the same process holds again. A forced rotation that isn't the 90 % mark shows it: a limit's own move still asks (`StopAtTheMarkTests`).
  func testCancelAndNotNowTakeTheProcessPassBackToo() async throws {
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
    let move = UsagePressure.limit(RotationTarget(account: .claudeWork, model: RotationFixture.model))
    for command in [OwnerCommand.cancel, .notNow] {
      let fixture = try await RotationFixture.make()
      var status = await fixture.coordinator.observe(fixture.observation(input: .limitBlocked, protected: [build], usage: move))
      XCTAssertEqual(status.wait, .backgroundProcesses([build]), "the banner names it")
      await fixture.coordinator.command(.rotateAnyway)
      await fixture.coordinator.command(command)

      status = await fixture.coordinator.observe(fixture.observation(input: .limitBlocked, protected: [build], usage: move))
      XCTAssertEqual(status.wait, .backgroundProcesses([build]), "\(command): it holds again")
      await expectEqual(await fixture.launcher.requests.count, 0)
    }
    XCTAssertEqual(RotationEpisode.none.overriding([build]).overriddenProcesses, [build.identity])
    XCTAssertEqual(RotationEpisode.none.overriding([build]).applying(.cancel).overriddenProcesses, [])
    XCTAssertNil(RotationEpisode.none.overriding(two).applying(.notNow).overriddenDependents)
  }

  /// ⟲ review-hold LOW 1: Not Now on the banner of an automatic pending rotation leaves the "Rotation held" badge
  /// — the same banner does not come back at the next observation. At the forced mark it asks again.
  func testNotNowOnTheBannerOfAPendingRotationLeavesTheHeldBadge() async throws {
    let fixture = try await RotationFixture.make()
    var status = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, dependents: two))
    XCTAssertEqual(status.wait, .subAgentsRunning(two))
    await fixture.coordinator.command(.notNow)

    status = await fixture.coordinator.observe(fixture.observation(fraction: 0.75, dependents: two))
    XCTAssertEqual(status.wait, .heldByOwner)
    status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: two))
    XCTAssertEqual(status.wait, .subAgentsRunning(two), "Not Now holds only until the forced mark")
  }

  // MARK: The late look

  /// ⟲ A sub-agent that started after the run began — none was there at the safe point — sends an automatic run
  /// back before the cutover: the predecessor is never ended, the fresh session ends, and the banner names it.
  /// Not a failure.
  func testASubAgentStartedDuringTheRunSendsItBack() async throws {
    let fixture = try await RotationFixture.make()
    let started = SessionDependents(subAgents: 1)
    await fixture.control.queueDependents([.none, started])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))

    let ended = await fixture.runEnd()

    let status = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(status.phase, .pending)
    XCTAssertEqual(status.wait, .subAgentsRunning(started))
    XCTAssertNil(status.lastRollback, "a hold, not a failure banner")
    let rollback = await fixture.coordinator.lastRollback
    XCTAssertEqual(rollback, .dependentsStarted(started))
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired: \(log)")
    XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)")
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    let active = try await fixture.lineage().activeGeneration
    XCTAssertEqual(active, .first)
  }

  /// ⟲ One that started in the handoff turn is caught right after the handoff is captured: no launch is spent.
  func testASubAgentStartedInTheHandoffTurnStopsBeforeALaunch() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueDependents([SessionDependents(subAgents: 1)])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.wait, .subAgentsRunning(SessionDependents(subAgents: 1)))
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  /// ⟲ After Rotate Anyway, more than the banner named at the last look sends the run back, and the banner asks
  /// again with the new count; the same count, or fewer, goes through (`testRotateAnywayOnTheBanner…`).
  func testMoreThanTheOwnerPassedAtTheLastLookAsksAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: two))
    let more = SessionDependents(teammates: 1, subAgents: 2)
    await fixture.control.queueDependents([two, more])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: .rotateAnyway, dependents: two))

    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .pending)
    XCTAssertEqual(ended?.wait, .subAgentsRunning(more))
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "\(log)")
  }

  /// ⟲ A full context's built handoff looks too: it asks the agent for nothing, so its one look is the last one.
  func testABuiltHandoffLooksBeforeItsCutover() async throws {
    let fixture = try await RotationFixture.make()
    let started = SessionDependents(teammates: 1)
    await fixture.control.queueDependents([started])
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.wait, .subAgentsRunning(started))
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "\(log)")
    XCTAssertTrue(log.contains("end#2"), "\(log)")
  }

  // MARK: The words

  func testTheHoldAndTheRollbackInWords() {
    XCTAssertEqual(
      RotationWait.subAgentsRunning(two).description, "1 teammate and 1 sub-agent still run — rotating ends them.")
    XCTAssertEqual(
      RotationWait.subAgentsRunning(SessionDependents(scheduledTasks: 1)).description,
      "1 scheduled task still runs — rotating ends it.")
    let rollback = RotationRollback.dependentsStarted(SessionDependents(subAgents: 1))
    XCTAssertEqual(rollback.description, "1 sub-agent started during the handoff")
    XCTAssertFalse(rollback.countsAsFailure)
    XCTAssertFalse(rollback.isShown)
    XCTAssertTrue(rollback.goesBackToTheSafePoint)
  }
}
