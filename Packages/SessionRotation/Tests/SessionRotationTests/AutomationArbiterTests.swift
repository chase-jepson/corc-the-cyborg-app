import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// S3 #9, A16, I20 — one arbiter per agent; one test per crossing.
final class AutomationArbiterTests: XCTestCase {
  func testOneStepHoldsTheAgentAtATime() async {
    let arbiter = AgentAutomationArbiter(agent: AgentID())
    guard case .granted(let delivery) = await arbiter.acquire(.delivery) else { return XCTFail("expected grant") }
    await expectEqual(await arbiter.acquire(.limitResume), .refused(.busy(.delivery)))
    await expectEqual(await arbiter.acquire(.rotation), .refused(.busy(.delivery)))
    await arbiter.release(AutomationLease(id: UUID(), action: .delivery))  // not the holder's lease
    await expectEqual(await arbiter.current, .delivery)
    await arbiter.release(delivery)
    await expectNil(await arbiter.current)
  }

  /// ⟲ The injector's check: only the current holder's lease holds the agent.
  func testOnlyTheCurrentHoldersLeaseHolds() async {
    let arbiter = AgentAutomationArbiter(agent: AgentID())
    guard case .granted(let delivery) = await arbiter.acquire(.delivery) else { return XCTFail("expected grant") }
    await expectTrue(await arbiter.holds(delivery))
    await expectEqual(await arbiter.holds(AutomationLease(id: UUID(), action: .delivery)), false)
    await arbiter.release(delivery)
    await expectEqual(await arbiter.holds(delivery), false)
  }

  func testDeliveryAndDeliverNowWaitWhileARotationRuns() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.arbiter.acquire(.delivery), .refused(.rotationInProgress))
    await expectEqual(await fixture.arbiter.acquire(.deliverNow), .refused(.rotationInProgress))
    XCTAssertEqual(ArbiterRefusal.rotationInProgress.description, "rotation in progress")
    fixture.turnEnds.release.signal()
    await fixture.coordinator.waitForRun()
    guard case .granted = await fixture.arbiter.acquire(.delivery) else { return XCTFail("free after the rotation") }
  }

  func testARotationWaitsWhileAMessageIsDelivered() async throws {
    let fixture = try await RotationFixture.make()
    guard case .granted(let delivery) = await fixture.arbiter.acquire(.delivery) else { return XCTFail("expected grant") }
    let waiting = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(waiting.phase, .awaitingSafePoint)
    XCTAssertEqual(waiting.wait, .otherAutomation(.busy(.delivery)))
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 0)
    await fixture.arbiter.release(delivery)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
  }

  func testALimitHitDuringRequestingHandoffRollsBackBeforeTheLimitPath() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.coordinator.status.phase, .requestingHandoff)
    let outcome = await fixture.arbiter.limitHit()
    XCTAssertEqual(outcome, .rotationRolledBack)
    // limitHit returned after the rollback: the agent is free for the limit path (A1).
    await expectNil(await fixture.arbiter.current)
    let status = await fixture.coordinator.status
    XCTAssertEqual(status.lastRollback, .usageLimit)
    let released = await fixture.log.contains("release#1")
    XCTAssertTrue(released)
  }

  func testALimitHitDuringAwaitingReadyRollsBackAndEndsTheSuccessor() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await expectEqual(await fixture.coordinator.status.phase, .awaitingReady)
    await expectEqual(await fixture.arbiter.limitHit(), .rotationRolledBack)
    let ended = await fixture.log.contains("end#2")
    XCTAssertTrue(ended)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    let cutover = await fixture.log.contains("journal:cutoverWon")
    XCTAssertFalse(cutover)
  }

  func testNoFailoverPastCutover() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.launcher.setAdoptGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.launcher.adopting.wait())
    await expectEqual(await fixture.coordinator.status.phase, .retiring)
    await expectEqual(await fixture.arbiter.acquire(.failover), .refused(.rotationFinishing))
    await expectEqual(await fixture.arbiter.limitHit(), .rotationFinishing)
    await fixture.coordinator.rotate(to: .codexPersonal, model: "gpt-6-sol", reason: .usageLimit, handoff: .commandOSBuilt)
    gate.signal()
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 1)
    try await expectEqual(try await fixture.lineage().activeGeneration, fixture.second.generation)
  }

  func testALimitHitWithNoRotationLeavesNothingToRollBack() async {
    let arbiter = AgentAutomationArbiter(agent: AgentID())
    await expectEqual(await arbiter.limitHit(), .noRotation)
    guard case .granted = await arbiter.acquire(.delivery) else { return XCTFail("expected grant") }
    await expectEqual(await arbiter.limitHit(), .noRotation)
  }
}
