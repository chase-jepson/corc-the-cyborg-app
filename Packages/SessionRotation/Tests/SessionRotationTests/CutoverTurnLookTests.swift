import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// C0b2 delta 1 (codex-cli 0.161.0): a Codex goal starts the predecessor's next turn on its own, 7 ms
/// after a turn end — the handoff turn's included — and that turn's work is in no handoff. The run looks
/// at the predecessor's turn right after the handoff is captured (before anything is saved or launched)
/// and once more before anything it can't undo: a turn end still settling is waited out (Cancel works); a
/// running turn sends the run back to the safe point. A turn Codex starts on its own in the predecessor
/// (A9's `turnStartedOnItsOwn`) does the same, at any step. Neither is "You typed", a banner, or a
/// failure; the second such rollback in a row holds every rotation until Try Again. Every fixture here is a
/// Codex session: a turn running in a Claude one is the session's own, with its own reason
/// (`OpenClaudeTurnLookTests`).
final class CutoverTurnLookTests: XCTestCase {
  private let reason = RotationRollback.turnStartedOnItsOwn

  /// Back at the safe point with nothing ended but the fresh session: no cutover, no retire, no failure.
  private func assertBackAtTheSafePoint(
    _ status: RotationStatus?, _ fixture: RotationFixture, successorStarted: Bool = true,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(status, "the run never ended", file: file, line: line)
    XCTAssertEqual(status.phase, .awaitingSafePoint, file: file, line: line)
    XCTAssertEqual(status.wait, .notAtPrompt(reason.description), file: file, line: line)
    XCTAssertNil(status.lastRollback, "a hold, not a banner", file: file, line: line)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired: \(log)", file: file, line: line)
    if successorStarted {
      XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)", file: file, line: line)
    } else {
      XCTAssertTrue(log.contains("release#1") && !log.contains { $0.hasPrefix("launch#") }, "\(log)", file: file, line: line)
    }
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0, file: file, line: line)
    XCTAssertFalse(guards.isStoppedByUser, "no one typed", file: file, line: line)
    let active = try await fixture.lineage().activeGeneration
    XCTAssertEqual(active, .first, file: file, line: line)
  }

  // MARK: The last look

  /// ⟲ A turn running at the last look — a goal continuation after the handoff turn — sends the run back
  /// to the safe point: the cutover never happens.
  func testATurnRunningAtTheLastLookGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.settled, .turnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture)
    await expectEqual(await fixture.log.count(prefix: "turn#1"), 2)
  }

  /// ⟲ A turn end still settling is waited out on the rotation's clock, then looked at again: settled,
  /// the cutover goes on; a continuation that started in the meantime sends the run back.
  func testASettlingTurnEndIsWaitedOutThenLookedAtAgain() async throws {
    let settled = try await RotationFixture.make(account: .codexPersonal)
    await settled.control.queueTurnLooks([.settled, .settling(0.3), .settled])
    async let advanced = settled.clock.advanceWhenSleeping(by: 0.3)
    let rotated = await settled.rotateFullyWithin()
    let didAdvance = await advanced
    XCTAssertTrue(didAdvance, "the run never waited for the turn end to settle")
    XCTAssertEqual(rotated?.phase, .rotated)
    await expectEqual(await settled.log.count(prefix: "turn#1"), 3)

    let continued = try await RotationFixture.make(account: .codexPersonal)
    await continued.control.queueTurnLooks([.settled, .settling(0.3), .turnRunning])
    async let advancedAgain = continued.clock.advanceWhenSleeping(by: 0.3)
    let back = await continued.rotateFullyWithin()
    _ = await advancedAgain
    try await assertBackAtTheSafePoint(back, continued)
  }

  /// ⟲ The look comes after the last process look and before `cutover`: the run is still `paused`,
  /// nothing is switched yet.
  func testTheLookComesBeforeTheCutover() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let seen = PhasesSeen()
    let coordinator = fixture.coordinator
    await fixture.control.setOnTurnLook { seen.set(await coordinator.phaseHistory) }

    let ended = await fixture.rotateFullyWithin()

    XCTAssertEqual(ended?.phase, .rotated)
    let phases = try XCTUnwrap(seen.value, "no turn look")
    XCTAssertEqual(phases.last, .paused, "\(phases)")
    XCTAssertFalse(phases.contains(.cutover), "\(phases)")
    let log = await fixture.log.entries
    let look = try XCTUnwrap(log.lastIndex(of: "turn#1"))
    XCTAssertGreaterThan(look, try XCTUnwrap(log.lastIndex(of: "scan#1")), "\(log)")
    XCTAssertLessThan(look, try XCTUnwrap(log.firstIndex(of: "messages.cutoverWon")), "\(log)")
  }

  /// Cancel while the turn end settles stops the run at once: nothing is switched.
  func testCancelWhileTheTurnEndSettlesStopsTheRun() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.settled, .settling(30)])
    let looked = PhasesSeen()
    await fixture.control.setOnTurnLook { [coordinator = fixture.coordinator] in
      if await coordinator.phaseHistory.last == .paused { looked.set([.paused]) }
    }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let isWaiting = await waitUntil { looked.value != nil && fixture.clock.hasSleeper(dueWithin: 30) }
    XCTAssertTrue(isWaiting, "the run never waited for the turn end")

    await fixture.coordinator.command(.cancel)
    let ended = await fixture.runEnd()

    XCTAssertEqual(ended?.phase, .rolledBack)
    XCTAssertEqual(ended?.lastRollback, .cancelled)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1") || log.contains("messages.cutoverWon"), "\(log)")
    XCTAssertTrue(log.contains("launch#2"), "Cancel ran before the successor launch: \(log)")
    XCTAssertTrue(
      log.contains("end#2") && log.contains("release#1"),
      "Cancel left the staged successor or predecessor hold: \(log)")
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  /// ⟲ review-cx3 delta S-a: a goal turn right after the handoff turn is seen before anything is saved
  /// or launched: no successor starts, and the rollback costs the handoff turn only.
  func testAGoalTurnAfterTheHandoffLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, successorStarted: false)
    await expectEqual(await fixture.launcher.requests.count, 0)
    await expectEqual(await fixture.archive.handoffs.count, 0, "nothing saved")
  }

  /// ⟲ A goal turn whose activity lands while the kickoff is made stops the run before the launch.
  func testActivityBeforeTheLaunchLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let coordinator = fixture.coordinator
    let predecessor = AgentRef(agentID: fixture.agent, generation: .first)
    await fixture.archive.setOnSave { kind in
      if kind == .kickoff { await coordinator.activity(.turnStartedOnItsOwn, of: predecessor) }
    }

    let ended = await fixture.rotateFullyWithin()

    XCTAssertEqual(ended?.phase, .awaitingSafePoint)
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  /// ⟲ review-cx3 delta LOW: a turn end that keeps settling is waited out at most `turnLookRounds`
  /// times, each wait followed by a look; still settling then, the run goes back to the safe point.
  func testASettlingTurnEndIsWaitedOutAtMostTurnLookRoundsTimes() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.settled] + Array(repeating: .settling(0.1), count: 6))
    let clock = fixture.clock
    let waits = WaitCounter()
    let driver = Task {
      while !Task.isCancelled {
        if clock.hasSleeper(dueWithin: 0.1) {
          waits.add()
          clock.advance(by: 0.1)
        }
        try? await Task.sleep(nanoseconds: 2_000_000)
      }
    }
    let ended = await fixture.rotateFullyWithin()
    driver.cancel()

    try await assertBackAtTheSafePoint(ended, fixture)
    XCTAssertEqual(waits.count, RotationCoordinator.turnLookRounds)
    await expectEqual(await fixture.log.count(prefix: "turn#1"), 1 + RotationCoordinator.turnLookRounds + 1)
  }

  // MARK: The goal hold (review-cx3 delta S-b)

  /// ⟲ Chase's own Rotate Now goes back to the safe point after a goal rollback and tries once more; the
  /// second goal rollback in a row holds it with words he sees, Try Again and Not Now, and nothing more is
  /// typed until Try Again.
  func testTheSecondGoalRollbackInARowHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning, .turnRunning])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let first = await fixture.runEnd()
    XCTAssertEqual(first?.wait, .notAtPrompt(reason.description))

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let second = await fixture.runEnd()
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .goalKeepsWorking)
    await expectEqual(await fixture.control.writes.count, 2)

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertEqual(held.wait, .goalKeepsWorking)
    await expectEqual(await fixture.control.writes.count, 2, "a held request types nothing")

    await fixture.coordinator.command(.tryAgain)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let retried = await fixture.runEnd()
    XCTAssertEqual(retried?.phase, .rotated)
    await expectEqual(await fixture.control.writes.count, 4, "the handoff request and Continue")
  }

  /// An automatic rotation holds the same way; Not Now drops Chase's own held request.
  func testTheGoalHoldStopsAutomaticRotationAndNotNowDropsARequest() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning, .turnRunning])
    _ = await fixture.rotateFullyWithin()
    let automatic = await fixture.rotateFullyWithin()
    XCTAssertEqual(automatic?.wait, .goalKeepsWorking)
    await expectEqual(await fixture.control.writes.count, 2)
    let stillDue = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    _ = await fixture.runEnd()
    XCTAssertEqual(stillDue.wait, .goalKeepsWorking, "the policy holds a due automatic rotation")
    await expectEqual(await fixture.control.writes.count, 2, "no third handoff request")

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    await fixture.coordinator.command(.notNow)
    let dropped = await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    XCTAssertNil(dropped.wait, "Not Now dropped the held request")
    XCTAssertNotEqual(dropped.phase, .pending)
    await expectEqual(await fixture.control.writes.count, 2)
  }

  /// Two automatic goal rollbacks in a row: the goal hold is on.
  private func heldForGoal(account: Subscription = .codexPersonal) async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: account)
    await fixture.control.queueTurnLooks([.turnRunning, .turnRunning])
    _ = await fixture.rotateFullyWithin()
    let held = await fixture.rotateFullyWithin()
    XCTAssertEqual(held?.wait, .goalKeepsWorking)
    return fixture
  }

  /// ⟲ Ruling change, b6 10-11 (was review-cx3 SF1: "the goal hold never stops a move the agent can't run a turn
  /// in"): the automatic path. The goal hold stands when the session turns full or hits a hard limit with no
  /// click: neither the built handoff nor the limit move starts by itself.
  func testTheGoalHoldStandsForAMoveTheAgentCantRunATurnIn() async throws {
    let full = try await heldForGoal()
    let atFull = await full.coordinator.observe(full.observation(input: .contextExhausted))
    _ = await full.runEnd(within: 1)
    XCTAssertEqual(atFull.phase, .pending, "the full context's built handoff started by itself")
    XCTAssertEqual(atFull.wait, .askFirst, "a full context asks first on every setting (Q115)")
    await expectEqual(await full.launcher.requests.count, 0)

    let limited = try await heldForGoal()
    let target = RotationTarget(account: .codexPersonal, model: "gpt-6-sol")
    let atLimit = await limited.coordinator.observe(limited.observation(input: .limitBlocked, usage: .limit(target)))
    _ = await limited.runEnd(within: 1)
    XCTAssertEqual(atLimit.phase, .pending, "the limit move started by itself")
    XCTAssertEqual(atLimit.wait, .goalKeepsWorking)
    await expectEqual(await limited.launcher.requests.count, 0)
  }

  /// ⟲ Ruling change, b6 10-11 (was review-cx3 SF1: "Chase's no-turn requests all pass the goal hold"): the
  /// request path. Start Fresh Session still passes — it is his own try and starts the count over. A limit move
  /// he asks for and his Rotate Now in a full session are held, as his Rotate Now is anywhere: Try Again, or
  /// Start Fresh Session, is the way out.
  func testOfChasesNoTurnRequestsOnlyStartFreshSessionPassesTheGoalHold() async throws {
    let startFresh = try await heldForGoal()
    await startFresh.coordinator.observe(startFresh.observation(input: .contextExhausted, owner: .startFreshSession))
    let fresh = await startFresh.runEnd()
    XCTAssertEqual(fresh?.phase, .rotated)

    let limitMove = try await heldForGoal()
    let moved = await limitMove.coordinator.rotate(
      to: .codexPersonal, model: "gpt-6-sol", reason: .usageLimit, handoff: .commandOSBuilt)
    _ = await limitMove.runEnd(within: 1)
    XCTAssertEqual(moved.phase, .pending, "the limit move he asked for started under the hold")
    XCTAssertEqual(moved.wait, .goalKeepsWorking)
    await expectEqual(await limitMove.launcher.requests.count, 0)
    await limitMove.coordinator.command(.tryAgain)
    await limitMove.coordinator.observe(limitMove.observation(fraction: 0.95))
    let afterTryAgain = await limitMove.runEnd()
    XCTAssertEqual(afterTryAgain?.phase, .rotated, "Try Again lets the kept move through")

    let rotateNowFull = try await heldForGoal()
    let built = await rotateNowFull.coordinator.observe(
      rotateNowFull.observation(input: .contextExhausted, owner: .rotateNow))
    _ = await rotateNowFull.runEnd(within: 1)
    XCTAssertEqual(built.phase, .pending, "his Rotate Now in a full session started under the hold")
    XCTAssertEqual(built.wait, .goalKeepsWorking)
    await expectEqual(await rotateNowFull.launcher.requests.count, 0)
  }

  /// ⟲ Ruling change, b6 10-11 (was: "a goal rollback of a no-turn move is no pause"): under the goal hold a full
  /// session starts no third run for a goal to roll back.
  func testUnderTheGoalHoldAFullSessionStartsNoRunForAGoalToRollBack() async throws {
    let fixture = try await heldForGoal(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning])
    let held = await fixture.coordinator.observe(fixture.observation(input: .contextExhausted))
    _ = await fixture.runEnd(within: 1)
    XCTAssertEqual(held.phase, .pending)
    XCTAssertEqual(held.wait, .askFirst, "a full context asks first on every setting (Q115)")
    await expectEqual(await fixture.launcher.requests.count, 0, "a fresh session started under the hold")
  }

  // MARK: The goal count (review-cx3 T1)

  /// ⟲ Only a won rotation, Try Again or the episode's end starts the goal count over (`OwnTurnCountTests`):
  /// a held write between two goal rollbacks does not, so goal, held write, goal holds.
  func testAHeldWriteBetweenGoalRollbacksDoesNotStartTheCountOver() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning, .turnRunning])
    await fixture.control.queueWriteOutcomes([.recorded, .held("The agent is working."), .recorded])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    _ = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let heldWrite = await fixture.runEnd()
    XCTAssertEqual(heldWrite?.wait, .notAtPrompt("The agent is working."))
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 1)

    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    let held = await fixture.runEnd()
    XCTAssertEqual(held?.wait, .goalKeepsWorking)
  }

  /// ⟲ A won rotation and Try Again each start the count over.
  func testAWinOrTryAgainStartsTheGoalCountOver() async throws {
    let won = try await RotationFixture.make(account: .codexPersonal)
    await won.control.queueTurnLooks([.turnRunning])
    await won.coordinator.observe(won.observation(fraction: 0.10, owner: .rotateNow))
    _ = await won.runEnd()
    await expectEqual(await won.coordinator.guards.goalRollbacks, 1)
    await won.coordinator.observe(won.observation(fraction: 0.10))
    let rotated = await won.runEnd()
    XCTAssertEqual(rotated?.phase, .rotated)
    await expectEqual(await won.coordinator.guards.goalRollbacks, 0)

    let tried = try await heldForGoal()
    await tried.coordinator.command(.tryAgain)
    await expectEqual(await tried.coordinator.guards.goalRollbacks, 0)
  }

  // MARK: A9 for a turn no one typed

  /// ⟲ A turn Codex starts on its own in the predecessor during the run rolls it back with its own reason
  /// — not "You typed" — back to the safe point, no failure.
  func testATurnStartedOnItsOwnGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let coordinator = fixture.coordinator
    let predecessor = AgentRef(agentID: fixture.agent, generation: .first)
    await fixture.control.setOnWrite { await coordinator.activity(.turnStartedOnItsOwn, of: predecessor) }

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, successorStarted: false)
  }
}

/// Counts the waits a driver moved the clock past.
private final class WaitCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int { lock.withLock { value } }

  func add() { lock.withLock { value += 1 } }
}

/// Polls `condition` every 5 ms for up to 10 s.
private func waitUntil(_ condition: () -> Bool) async -> Bool {
  for _ in 0..<2_000 {
    if condition() { return true }
    try? await Task.sleep(nanoseconds: 5_000_000)
  }
  return condition()
}

/// The phases a hook saw, set once from another task.
private final class PhasesSeen: @unchecked Sendable {
  private let lock = NSLock()
  private var phases: [RotationPhase]?

  var value: [RotationPhase]? { lock.withLock { phases } }

  /// The newest call wins: the look before the cutover is a run's last.
  func set(_ value: [RotationPhase]) { lock.withLock { phases = value } }
}
