import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-s3 on f9c43d8b: one test per finding (each revert-checked), plus the three surviving
/// mutants it named (M4b, M6b, M7).
final class ReviewFixTests: XCTestCase {
  private let codex = RotationTarget(account: .codexPersonal, model: "gpt-6-sol")

  // MARK: #1 (HIGH) — a launch that reports the wrong ref

  func testAWrongSuccessorRefEndsTheLaunchedProcessNeverThePredecessor() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setReportedRef(fixture.first)  // the launch claims to be generation 1
    let status = await fixture.rotateFully()
    guard case .successorDidNotStart = status.lastRollback else { return XCTFail("got \(String(describing: status.lastRollback))") }
    let predecessorEnded = await fixture.log.contains("end#1")
    XCTAssertFalse(predecessorEnded, "the predecessor is never ended for a stray launch")
    let ended = await fixture.control.endedProcesses
    XCTAssertEqual(ended, [AgentProcessIdentity(pid: 1_002, startMicroseconds: 2)])
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, .first)
    let stray = try XCTUnwrap(lineage.record(of: fixture.second.generation))
    XCTAssertEqual(stray.process, AgentProcessIdentity(pid: 1_002, startMicroseconds: 2))
    XCTAssertEqual(stray.status, .rolledBack)
    XCTAssertTrue(stray.isRetired)
  }

  func testAStrayThatWillNotEndStaysInTheJournalForRecovery() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await fixture.control.setOnEndProcess { _ = await coordinator.status }
    await fixture.launcher.setReportedRef(fixture.first)
    await fixture.control.setEndsSucceed(false)
    await fixture.rotateFully()
    let stray = try await unwrap(try await fixture.lineage().awaitingRetirement.first)
    XCTAssertEqual(stray.generation, fixture.second.generation)
    XCTAssertEqual(stray.process, AgentProcessIdentity(pid: 1_002, startMicroseconds: 2))
  }

  // MARK: #2 — typing during the request write

  func testTypingDuringTheRequestWriteIsYourInputNotAFailure() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let predecessor = fixture.first
    await fixture.control.setOnWrite { await coordinator.activity(.userInput, of: predecessor) }
    await fixture.control.setWriteOutcome(.uncertain)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .youTyped)
    let guards = await fixture.coordinator.guards
    XCTAssertTrue(guards.isStoppedByUser)
    XCTAssertEqual(guards.consecutiveFailures, 0)
  }

  // MARK: #3 — automatic usage moves keep every loop-guard hold

  func testAnAutomaticUsageMoveIsHeldByTheHourlyCap() async throws {
    let fixture = try await RotationFixture.make()
    var generation = Generation.first
    for _ in 1...3 {
      await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.1, work: GenerationWork(turns: 1, workingTime: 0, compacted: false)))
      await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.75, work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
      await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
      generation = try generation.next()
    }
    let held = await fixture.coordinator.observe(fixture.observation(
      generation, fraction: 0.1, input: .limitBlocked, usage: .limit(codex), work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
    XCTAssertEqual(held.wait, .hourlyLimit)
    await fixture.coordinator.waitForRun()
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 3)
  }

  // MARK: #4 — a reading taken while the successor is adopted is kept

  func testAFirstReadingDuringAdoptKeepsTheLargeHandoffHold() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.launcher.setAdoptGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.launcher.adopting.wait())
    let successor = fixture.second.generation
    await fixture.coordinator.observe(fixture.observation(successor, fraction: 0.75, work: GenerationWork(turns: 1, workingTime: 0, compacted: false)))
    gate.signal()
    await fixture.coordinator.waitForRun()
    let later = await fixture.coordinator.observe(fixture.observation(successor, fraction: 0.95, work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
    XCTAssertEqual(later.wait, .largeHandoff)
  }

  // MARK: #5, #12 — a held request is bounded and never a blank banner

  func testARequestHeldThreeTimesInARowBecomesAFailure() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.held("agent is working"))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    let first = await fixture.coordinator.waitForRun()
    XCTAssertEqual(first.phase, .awaitingSafePoint)
    XCTAssertEqual(first.wait, .notAtPrompt("agent is working"))
    XCTAssertNil(first.lastRollback)
    for _ in 1...5 {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.1))
      await fixture.coordinator.waitForRun()
    }
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 3)
    let status = await fixture.coordinator.status
    XCTAssertEqual(status.lastRollback, .writeHeld("agent is working"))
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 1)
    let leases = await fixture.control.leases
    XCTAssertEqual(leases.map(\.action), [.rotation, .rotation, .rotation])  // each write carries its lease
  }

  // MARK: #7 — only the predecessor's activity counts

  func testTheSuccessorsKickoffTurnIsNotPredecessorActivity() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    await fixture.coordinator.activity(.turnStarted(prompt: kickoff), of: fixture.second)
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    fixture.turnEnds.release.signal()
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
  }

  // MARK: #8 — a held Continue is dropped on use (`HeldContinueTests`: no time limit)

  private func heldContinueFixture() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueWriteOutcomes([.recorded, .held("agent is working")])
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second)
    return fixture
  }

  private func continues(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  func testInputInTheSuccessorDropsAHeldContinue() async throws {
    let fixture = try await heldContinueFixture()
    await fixture.coordinator.activity(.userInput, of: fixture.second)
    await expectNil(await fixture.coordinator.pendingContinue)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await expectEqual(await continues(fixture), 1)
  }

  // MARK: #9 — a cutover write that throws

  func testACutoverThatLandedBeforeItsErrorIsAWin() async throws {
    let fixture = try await RotationFixture.make {
      FaultJournal(inner: $0, trigger: "cutoverWon", fault: .landThenFail(.ioFailed(path: "/private/tmp/x/lineage.log", code: 5)))
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    let successorEnded = await fixture.log.contains("end#2")
    XCTAssertFalse(successorEnded)
  }

  func testACutoverWhoseOutcomeIsUnknownEndsNothing() async throws {
    let fixture = try await RotationFixture.make {
      FaultJournal(inner: $0, trigger: "cutoverWon", fault: .failBlind(.ioFailed(path: "/private/tmp/x/lineage.log", code: 5)))
    }
    let status = await fixture.rotateFully()
    XCTAssertNotNil(status.automationOff)
    let successorEnded = await fixture.log.contains("end#2")
    let predecessorEnded = await fixture.log.contains("end#1")
    XCTAssertFalse(successorEnded)
    XCTAssertFalse(predecessorEnded)
  }

  // MARK: #11 — STATUS with Markdown emphasis

  func testStatusLineWithMarkdownEmphasis() {
    XCTAssertEqual(HandoffCapture.status(of: "**STATUS:** working"), .working)
    XCTAssertEqual(HandoffCapture.status(of: "STATUS: **done**"), .done)
    XCTAssertEqual(HandoffCapture.status(of: "__STATUS:__ `blocked`"), .blocked)
  }

  // MARK: #13 — a rollback record the journal refuses turns automation off

  func testARefusedRollbackRecordTurnsAutomationOff() async throws {
    let fixture = try await RotationFixture.make {
      FaultJournal(inner: $0, trigger: "rolledBack", fault: .fail(.readOnly(.lockLost)))
    }
    fixture.turnEnds.setFirst(.reply("Hello"))
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .successorNotConfirmed)
    XCTAssertNotNil(status.automationOff)
  }

  // MARK: Surviving mutants

  func testAnUnrelatedTurnDuringTheHandoffRequestRollsBack() async throws {  // M4b
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await fixture.coordinator.activity(.turnStarted(prompt: "fix the failing test"), of: fixture.first)
    // No record says Claude started it within the record wait: it was typed (review-cl3b SHOULD-2).
    await expectTrue(await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.ownTurnRecordWait))
    let end = await fixture.runEnd()
    let ended = try XCTUnwrap(end, "the run never ended")
    XCTAssertEqual(ended.lastRollback, .youTyped)
  }

  func testALimitHitAtPausedDoesNotRollBack() async throws {  // M6b
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setLockGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.control.locking.wait())
    await expectEqual(await fixture.coordinator.status.phase, .paused)
    await expectEqual(await fixture.arbiter.limitHit(), .rotationFinishing)
    gate.signal()
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
  }

  func testAThirdConflictInARowIsALostCutoverNotAJournalFailure() async throws {  // M7
    let fixture = try await RotationFixture.make { inner in
      InterleavingJournal(
        inner: inner, trigger: "phase.paused",
        other: [.rotationPhase(phase: RotationPhase.awaitingReady.rawValue, successor: try! Generation.first.next())],
        times: 3)
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .lostCutover)
    XCTAssertNil(status.automationOff)
  }
}

/// review-s3 delta on 3605742a: a launch that hands back another generation's process identity (the
/// predecessor's) must never get it recorded or signalled — now or by launch recovery.
final class BorrowedIdentityTests: XCTestCase {
  private func recoveryEnds(_ fixture: RotationFixture) async -> [AgentProcessIdentity] {
    let control = FakeControl(log: EventLog())
    _ = await RotationRecovery(store: fixture.store, control: control, clock: fixture.clock).recover()
    return await control.endedProcesses
  }

  func testAStrayWithThePredecessorsWholeHandleIsDiscardedNotSignalled() async throws {  // Q1
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setReportedRef(fixture.first)
    await fixture.launcher.setReportedProcess(RotationFixture.firstProcess)
    let status = await fixture.rotateFully()
    guard case .successorDidNotStart = status.lastRollback else { return XCTFail("got \(String(describing: status.lastRollback))") }
    await expectEqual(await fixture.control.endedProcesses, [])
    await expectEqual(await fixture.log.contains("end#1"), false)
    let stray = try await unwrap(await fixture.launcher.launched.first)
    await expectEqual(await fixture.launcher.discarded, [stray.paneID])
    let record = try await unwrap(try await fixture.lineage().record(of: fixture.second.generation))
    XCTAssertNil(record.process)
    await expectEqual(await recoveryEnds(fixture), [])
  }

  func testAStrayThatWillNotEndNeverLeavesThePredecessorsIdentityForRecovery() async throws {  // Q1b
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setReportedRef(fixture.first)
    await fixture.launcher.setReportedProcess(RotationFixture.firstProcess)
    await fixture.control.setEndsSucceed(false)
    await fixture.rotateFully()
    let ended = await recoveryEnds(fixture)
    XCTAssertFalse(ended.contains(RotationFixture.firstProcess), "recovery must never end the active predecessor")
  }

  func testTheRightRefWithThePredecessorsProcessRollsBackByRef() async throws {  // Q2
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setReportedProcess(RotationFixture.firstProcess)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .successorDidNotStart("it reported another generation's process"))
    await expectEqual(await fixture.log.contains("end#2"), true)  // the successor, by its own ref
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.control.endedProcesses, [])
    let record = try await unwrap(try await fixture.lineage().record(of: fixture.second.generation))
    XCTAssertNil(record.process)
    await expectEqual(await recoveryEnds(fixture), [])
  }

  func testAStrayWithNoProcessIsDiscardedThisSession() async throws {  // Q3
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    await fixture.launcher.setOnDiscard { _ = await coordinator.status }
    await fixture.launcher.setReportedRef(fixture.first)
    await fixture.launcher.setReportedProcess(nil)
    await fixture.rotateFully()
    let stray = try await unwrap(await fixture.launcher.launched.first)
    await expectEqual(await fixture.launcher.discarded, [stray.paneID])
    let record = try await unwrap(try await fixture.lineage().record(of: fixture.second.generation))
    XCTAssertTrue(record.isRetired)
  }

  func testALostRotationKeepsThePredecessorLocked() async throws {  // LOW: unknown cutover outcome
    let fixture = try await RotationFixture.make {
      FaultJournal(inner: $0, trigger: "cutoverWon", fault: .failBlind(.ioFailed(path: "/private/tmp/x/lineage.log", code: 5)))
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.automationOff, "Corc lost track of this rotation — restart Corc to finish it.")
    await expectEqual(await fixture.log.contains("unlock#1"), false)
    await expectEqual(await fixture.log.contains("release#1"), false)
    await expectEqual(await fixture.log.contains("end#2"), false)
  }
}

/// review-i1c B4: an adopt that refuses after a won cutover never ends the predecessor.
final class AdoptOutcomeTests: XCTestCase {
  /// ⟲ The successor could not take the cell: the predecessor is not ended, keeps its input lock and
  /// hold (nothing is typed into either session), the journal keeps generation 2 active for launch
  /// recovery, and automation turns off saying why.
  func testARefusedAdoptNeverEndsThePredecessor() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setAdoptOutcome(.refused("the views can't take it over yet"))

    let status = await fixture.rotateFully()

    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("unlock#1"), false)
    await expectEqual(await fixture.log.contains("release#1"), false)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, fixture.second.generation)
    XCTAssertFalse(try XCTUnwrap(lineage.record(of: .first)).isRetired)
    XCTAssertEqual(
      status.automationOff,
      "The fresh session couldn't take this session's place (the views can't take it over yet) — restart Corc to finish the handoff.")
  }

  /// ⟲ An adopt with a warning still retires the predecessor, and the pane's status says the warning.
  func testAnAdoptWarningIsShownAndThePredecessorStillRetires() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setAdoptOutcome(.adopted(warning: "Handed over, but not saved for relaunch."))

    let status = await fixture.rotateFully()

    await expectEqual(await fixture.log.contains("end#1"), true)
    XCTAssertEqual(status.phase, .rotated)
    XCTAssertEqual(status.adoptWarning, "Handed over, but not saved for relaunch.")
  }
}
