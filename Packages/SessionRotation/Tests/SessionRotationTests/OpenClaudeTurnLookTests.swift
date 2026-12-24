import enum AgentSignalsCore.HandoffMark
import enum AgentSignalsCore.InjectionHold
import enum AgentSignalsCore.TurnSettle
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-install MUST-1 and review-rot4: a Claude predecessor whose own turn is open at a look is never retired
/// — for every plan. A CommandOS-built handoff asks the agent for nothing, so no turn end of its own comes
/// before the cutover. And after a written handoff is captured, a turn can start with no `UserPromptSubmit` for
/// A9 to hear: a teammate's idle notice starts one live (V1n). The run goes back to the safe point, with no
/// banner and no failure. A turn that is over — the handoff turn's own, or one a true "Prompt is too long" ended
/// — is settled, and the rotation goes on.
final class OpenClaudeTurnLookTests: XCTestCase {
  /// Back at the safe point: nothing ended but the fresh session, no failure, no own-turn count, no "You typed".
  private func assertBackAtTheSafePoint(
    _ ended: RotationStatus?, _ fixture: RotationFixture, reason: RotationReason, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(ended, "the run never ended", file: file, line: line)
    XCTAssertEqual(status.phase, .awaitingSafePoint, file: file, line: line)
    XCTAssertEqual(status.wait, .notAtPrompt(InjectionHold.agentWorking.text), file: file, line: line)
    XCTAssertEqual(status.reason, reason, file: file, line: line)
    XCTAssertNil(status.lastRollback, "a hold, not a banner", file: file, line: line)
    let rollback = await fixture.coordinator.lastRollback
    XCTAssertEqual(rollback, .turnStillRunning, file: file, line: line)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired mid-turn: \(log)", file: file, line: line)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0, file: file, line: line)
    XCTAssertEqual(guards.goalRollbacks, 1, "counted with the own-turn rollbacks (review-cl4 3e)", file: file, line: line)
    XCTAssertFalse(guards.isStoppedByUser, file: file, line: line)
    let active = try await fixture.lineage().activeGeneration
    XCTAssertEqual(active, .first, file: file, line: line)
  }

  /// ⟲ With no turn open both plans rotate as before. Each looks twice: before anything is saved or launched
  /// (after a written handoff's capture; after a built one is built) and before the cutover.
  func testWithNoTurnOpenEveryPlanRotates() async throws {
    let built = try await RotationFixture.make()
    await built.coordinator.observe(built.observation(input: .contextExhausted, owner: .startFreshSession))
    let fresh = await built.runEnd()
    XCTAssertEqual(fresh?.phase, .rotated, "a true full context still rotates")
    await expectEqual(await built.log.count(prefix: "turn#1"), 2)
    let builtMarks = await built.control.lookMarks
    guard case .built? = builtMarks.first, case .built? = builtMarks.last, builtMarks.count == 2 else {
      return XCTFail("a built handoff's mark is when CommandOS began to build it: \(builtMarks)")
    }

    let written = try await RotationFixture.make()
    let rotated = await written.rotateFullyWithin()
    XCTAssertEqual(rotated?.phase, .rotated)
    await expectEqual(await written.log.count(prefix: "turn#1"), 2)
    // The handoff request's own nonce (the fixture's first): the turn end that answered it is the mark.
    await expectEqual(await written.control.lookMarks, [.reply(nonce: "AB00000000000001"), .reply(nonce: "AB00000000000001")])
  }

  /// ⟲ A built handoff: a Claude turn that already runs is found before anything is launched — it costs no
  /// fresh session (review-cl4 3e) — and one that runs at the last look is never retired.
  func testAClaudeTurnRunningUnderABuiltHandoffIsNeverRetired() async throws {
    let early = try await RotationFixture.make()
    await early.control.queueTurnLooks([.turnRunning])
    await early.coordinator.observe(early.observation(input: .contextExhausted, owner: .startFreshSession))
    let endedEarly = await early.runEnd()
    try await assertBackAtTheSafePoint(endedEarly, early, reason: .contextFull)
    await expectEqual(await early.launcher.requests.count, 0)

    let late = try await RotationFixture.make()
    await late.control.queueTurnLooks([.settled, .turnRunning])
    await late.coordinator.observe(late.observation(input: .contextExhausted, owner: .startFreshSession))
    let endedLate = await late.runEnd()
    try await assertBackAtTheSafePoint(endedLate, late, reason: .contextFull)
    let log = await late.log.entries
    XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)")
  }

  /// ⟲ review-H E6, "at most two": Chase's Rotate Now, and every try finds the lead's turn running at the last
  /// look. Each try costs a handoff turn and a fresh session, so the second in a row holds every rotation until
  /// Try Again, on the banner that says so. Before, five tries typed five requests and launched five sessions.
  func testATurnStillRunningTwiceInARowHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks(Array(repeating: [TurnSettle.settled, .turnRunning], count: 5).flatMap { $0 })
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    var last = await fixture.runEnd()
    XCTAssertEqual(last?.phase, .awaitingSafePoint, "the first rollback goes back to the safe point")
    for _ in 1..<5 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      last = await fixture.runEnd()
    }

    XCTAssertEqual(last?.phase, .pending)
    XCTAssertEqual(last?.wait, .backgroundTasksKeepWorking, "held until Try Again, in Claude's words")
    await expectEqual(await fixture.log.count(prefix: "write#1"), 2)
    await expectEqual(await fixture.launcher.requests.count, 2)
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.goalRollbacks, 2)
    XCTAssertEqual(guards.consecutiveFailures, 0, "still no failure")
  }

  /// ⟲ review-rot4: a written handoff was captured, and then the predecessor's turn runs at the last look — it
  /// started with no prompt, so A9 heard nothing. No cutover: the handoff no longer says where the work is.
  func testAClaudeTurnRunningAfterAWrittenHandoffIsNeverRetired() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .turnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, reason: .context)
    let log = await fixture.log.entries
    XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "the fresh session ends: \(log)")
  }

  /// ⟲ One that already runs right after the handoff is captured stops the run before a launch is spent.
  func testAClaudeTurnRunningRightAfterTheHandoffStopsBeforeALaunch() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.turnRunning])

    let ended = await fixture.rotateFullyWithin()

    try await assertBackAtTheSafePoint(ended, fixture, reason: .context)
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  /// ⟲ Chase's own prompt stops the run in its own words: when A9 heard his key first, the look's answer
  /// changes nothing of "You typed".
  func testTheOwnersOwnInputKeepsItsWords() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .turnRunning])
    let coordinator = fixture.coordinator
    let first = fixture.first
    let looks = LookCount()
    await fixture.control.setOnTurnLook {
      if looks.next() == 2 { await coordinator.activity(.userInput, of: first) }
    }

    let ended = await fixture.rotateFullyWithin()

    XCTAssertEqual(ended?.lastRollback, .youTyped)
    let guards = await fixture.coordinator.guards
    XCTAssertTrue(guards.isStoppedByUser)
  }

  // MARK: Anything the main chain did after the handoff was taken (addendum H, extended)

  /// ⟲ review-rot4: the predecessor's main chain did something after its handoff — an idle-notice turn that came
  /// and went, a `Stop` that still waits. No turn is open, yet the handoff is stale: the run rolls back with
  /// A9's own-turn reason. Not a failure, nothing shown, back to the safe point; the fresh session ends and the
  /// predecessor is never retired.
  func testActivitySinceTheHandoffRollsBackAsAnOwnTurn() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .activitySinceHandoff])

    let ended = await fixture.rotateFullyWithin()

    let status = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description))
    XCTAssertEqual(status.lastRollback, .keptWorkingAfterHandoff, "its own words at the safe point (Q121)")
    let rollback = await fixture.coordinator.lastRollback
    XCTAssertEqual(rollback, .keptWorkingAfterHandoff)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired with a stale handoff: \(log)")
    XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)")
    let guards = await fixture.coordinator.guards
    XCTAssertEqual(guards.consecutiveFailures, 0)
    XCTAssertEqual(guards.goalRollbacks, 1, "counted as a turn the agent started on its own")
  }

  /// ⟲ At the look right after the capture it stops the run before a launch is spent.
  func testActivityRightAfterTheCaptureStopsBeforeALaunch() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.activitySinceHandoff])
    let ended = await fixture.rotateFullyWithin()
    XCTAssertEqual(ended?.wait, .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description))
    await expectEqual(await fixture.launcher.requests.count, 0)
  }

  /// ⟲ The bound: each try costs a handoff turn, so the second such rollback in a row holds every rotation
  /// until Try Again — the same hold as for turns Claude starts on its own. Try Again lets the next run go.
  func testTheSecondStaleHandoffInARowHoldsUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .activitySinceHandoff, .settled, .activitySinceHandoff])
    let first = await fixture.rotateFullyWithin()
    XCTAssertEqual(first?.wait, .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description))

    let second = await fixture.rotateFullyWithin()
    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .keptWorkingAfterHandoff)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(held.wait, .keptWorkingAfterHandoff, "nothing starts on its own")
    await expectEqual(await fixture.launcher.requests.count, 2)

    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: .tryAgain))
    let retried = await fixture.runEnd()
    XCTAssertEqual(retried?.phase, .rotated)
  }

  /// ⟲ A built handoff goes back the same way: the first such rollback goes to the safe point, in a full session too.
  func testActivityAfterABuiltHandoffGoesBackToo() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueTurnLooks([.settled, .activitySinceHandoff])
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .awaitingSafePoint)
    XCTAssertEqual(ended?.wait, .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description))
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "\(log)")
  }

  /// ⟲ The same look in a Codex session keeps its own reason: a Codex turn that runs is a goal's.
  func testACodexTurnRunningAtTheLookKeepsItsReason() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.control.queueTurnLooks([.turnRunning])
    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    _ = await fixture.runEnd()
    let rollback = await fixture.coordinator.lastRollback
    XCTAssertEqual(rollback, .turnStartedOnItsOwn)
  }

  func testTheRollbackIsNoFailureAndGoesBackToTheSafePoint() {
    let rollback = RotationRollback.turnStillRunning
    XCTAssertFalse(rollback.countsAsFailure)
    XCTAssertFalse(rollback.isShown)
    XCTAssertFalse(rollback.isOwnersInput)
    XCTAssertTrue(rollback.goesBackToTheSafePoint)
    XCTAssertEqual(rollback.description, "The agent is working.")
  }
}

/// Counts the looks of one run, from the look's own hook.
private final class LookCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func next() -> Int {
    lock.withLock {
      count += 1
      return count
    }
  }
}
