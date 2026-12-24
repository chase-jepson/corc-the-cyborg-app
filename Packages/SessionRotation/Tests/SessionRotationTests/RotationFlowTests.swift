import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// S3 #4–#8 — one rotation through the live protocols: capture, readiness and its deadline, identity
/// records, Continue, the request-turn exception to A9, and held or unconfirmed writes.
final class RotationFlowTests: XCTestCase {
  // MARK: Identity (I12, S3 #8)

  func testRotationRecordsTheSuccessorsReasonAccountModelAndConversation() async throws {
    let fixture = try await RotationFixture.make()
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    let lineage = try await fixture.lineage()
    let successor = try XCTUnwrap(lineage.active)
    XCTAssertEqual(successor.generation, fixture.second.generation)
    XCTAssertEqual(successor.start.reason, .rotation)
    XCTAssertEqual(successor.start.account, RotationFixture.account)
    XCTAssertEqual(successor.start.model, RotationFixture.model)
    XCTAssertEqual(successor.conversation, ConversationID("conv-2"))
    XCTAssertEqual(successor.process, AgentProcessIdentity(pid: 1_002, startMicroseconds: 2))
    let reasonRecorded = await fixture.log.contains("journal:phase.reason.context")
    XCTAssertTrue(reasonRecorded)
    XCTAssertEqual(RotationLineageNames.reason(fromPhase: "reason.context"), .context)
  }

  func testRotateToAnotherAccountIsAFailoverOnItsTarget() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setConversation(.boundLater)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    await fixture.coordinator.rotate(to: .codexPersonal, model: "gpt-6-sol", reason: .owner, handoff: .agentWritten)
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let successor = try await unwrap(try await fixture.lineage().active)
    XCTAssertEqual(successor.start.reason, .failover)
    XCTAssertEqual(successor.start.account, .codexPersonal)
    XCTAssertEqual(successor.start.model, "gpt-6-sol")
    XCTAssertEqual(successor.conversation, ConversationID("rollout-2"))
    let request = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(request.target, RotationTarget(account: .codexPersonal, model: "gpt-6-sol"))
    XCTAssertEqual(request.predecessor, fixture.first)
  }

  func testASuccessorThatNeverBindsIsNotCutOver() async throws {  // A23
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setConversation(.never)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .successorNotBound)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  // MARK: Capture (S3 #5)

  func testTheHandoffIsSavedAndTheKickoffCarriesItWithADistinctReadinessNonce() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.messages.setUnconfirmed([UnconfirmedMessage(id: "7F3A91C2", sender: "codex·personal·sol 1", firstLine: "Hi")])
    await fixture.rotateFully()
    let request = try await unwrap(await fixture.control.writtenLines.first)
    XCTAssertEqual(request, RotationTemplates.handoffRequest(nonce: "AB00000000000001"))
    let saved = await fixture.archive.handoffs
    XCTAssertEqual(saved, ["Goal: ship it.\nSTATUS: working"])
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("Goal: ship it."))
    XCTAssertTrue(kickoff.contains("CORC-READY AB00000000000002"))
    XCTAssertFalse(kickoff.contains("AB00000000000001"))
    XCTAssertTrue(kickoff.contains("7F3A91C2"))
    let status = await fixture.coordinator.status
    XCTAssertNotNil(status.handoffFile)
  }

  func testAReplyWithoutThisRotationsHandoffRollsBack() async throws {
    for script in [FakeTurnEnds.Script.reply("Sure, all done."), .foreignNonce] {
      let fixture = try await RotationFixture.make()
      fixture.turnEnds.setHandoff(script)
      let status = await fixture.rotateFully()
      XCTAssertEqual(status.lastRollback, .handoffNotReceived)
      let launches = await fixture.launcher.requests.count
      XCTAssertEqual(launches, 0)
    }
  }

  func testHandoffDeadlineIsTenMinutes() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.wait)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    try await waitForSleeper(fixture.clock)
    fixture.clock.advance(by: 10 * 60 - 1)  // the plan's 10 minutes, not the constant under test
    try await Task.sleep(nanoseconds: 50_000_000)
    await expectEqual(await fixture.coordinator.status.phase, .requestingHandoff)
    fixture.clock.advance(by: 1)
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .noHandoff)
  }

  // MARK: Readiness (S3 #6)

  func testReadinessDeadlineIsFiveMinutesAndThePredecessorKeepsAuthority() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setFirst(.wait)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    try await waitForSleeper(fixture.clock)
    fixture.clock.advance(by: 5 * 60 - 1)  // the plan's 5 minutes, not the constant under test
    try await Task.sleep(nanoseconds: 50_000_000)
    await expectEqual(await fixture.coordinator.status.phase, .awaitingReady)
    fixture.clock.advance(by: 1)
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.lastRollback, .successorNotConfirmed)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    let ended = await fixture.log.contains("end#2")
    XCTAssertTrue(ended)
  }

  // MARK: Continue (S3 #7)

  func testContinueIsWrittenOnlyForStatusWorking() async throws {
    for (status, expectsContinue) in [("working", true), ("waiting", false), ("done", false), ("blocked", false), ("maybe", false)] {
      let fixture = try await RotationFixture.make()
      fixture.turnEnds.setHandoff(.handoff(status: status))
      await fixture.rotateFully()
      let writes = await fixture.control.writes
      let continued = writes.contains { $0.0.hasSuffix("Continue with the next step from the handoff.") && $0.1 == fixture.second }
      XCTAssertEqual(continued, expectsContinue, "STATUS: \(status)")
    }
  }

  func testAHeldContinueIsRetriedAtTheSuccessorsNextPrompt() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueWriteOutcomes([.recorded, .held("agent is working")])  // request, then Continue
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second)

    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, input: .busy("agent is working")))
    await expectEqual(await fixture.coordinator.pendingContinue, fixture.second)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    await expectNil(await fixture.coordinator.pendingContinue)
    let continues = await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
    XCTAssertEqual(continues, 2)
  }

  // MARK: Loop guard (I16)

  func testASuccessorThatStartsAtOrAbovePendingOnlyRotatesByHand() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.rotateFully()
    let successor = fixture.second.generation
    let firstTurn = GenerationWork(turns: 1, workingTime: 0, compacted: false)
    let large = await fixture.coordinator.observe(fixture.observation(successor, fraction: 0.75, work: firstTurn))
    XCTAssertEqual(large.wait, .largeHandoff)
    let later = GenerationWork(turns: 6, workingTime: 600, compacted: false)
    let forced = await fixture.coordinator.observe(fixture.observation(successor, fraction: 0.95, work: later))
    XCTAssertEqual(forced.wait, .largeHandoff)
    await fixture.coordinator.observe(fixture.observation(successor, fraction: 0.95, owner: .rotateNow, work: later))
    await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
  }

  func testTheHourlyCapHoldsTheFourthAutomaticRotation() async throws {
    let fixture = try await RotationFixture.make()
    var generation = Generation.first
    for _ in 1...3 {
      await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.1, work: GenerationWork(turns: 1, workingTime: 0, compacted: false)))
      await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.75, work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
      await expectEqual(await fixture.coordinator.waitForRun().phase, .rotated)
      fixture.clock.advance(by: 60)
      generation = try generation.next()
    }
    await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.1, work: GenerationWork(turns: 1, workingTime: 0, compacted: false)))
    let held = await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.75, work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
    XCTAssertEqual(held.wait, .hourlyLimit)
    fixture.clock.advance(by: 60 * 60)
    let free = await fixture.coordinator.observe(fixture.observation(generation, fraction: 0.75, work: GenerationWork(turns: 5, workingTime: 0, compacted: false)))
    XCTAssertNil(free.wait)
    await fixture.coordinator.waitForRun()
  }

  // MARK: A9 and the request's own turn

  func testTheHandoffRequestsOwnTurnIsNotActivity() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    let request = RotationTemplates.handoffRequest(nonce: "AB00000000000001")
    await fixture.coordinator.activity(.turnStarted(prompt: request), of: fixture.first)
    fixture.turnEnds.release.signal()
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
  }

  func testYourInputDuringTheHandoffStopsRotationUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    let stopped = await fixture.coordinator.waitForRun()
    XCTAssertEqual(stopped.lastRollback, .youTyped)
    XCTAssertEqual(stopped.lastRollback?.description, "You typed in this session — rotation stopped.")

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(held.wait, .stoppedByYourInput)
    fixture.turnEnds.setHandoff(.handoff(status: "done"))
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, owner: .tryAgain))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
  }

  // MARK: Writes that do not land

  func testAHeldRequestGoesBackToWaitingWithoutAFailure() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.held("you are typing in this session"))
    let status = await fixture.rotateFully()
    XCTAssertNil(status.lastRollback)
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    try await expectNil(try await fixture.lineage().rotation)
  }

  func testAnUnconfirmedRequestRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setWriteOutcome(.uncertain)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .inputNotConfirmed)
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 1)
  }

  /// ⟲ Mutant: the provider not asked (CX8j). A Codex request left in the box goes straight to the wait that says what to do. Claude's rotation is proven live and must not change: its rollback stands as it was.
  func testOnlyACodexRequestLeftInTheBoxWaitsInItsOwnWords() async throws {
    let claude = try await RotationFixture.make()
    await claude.control.setWriteOutcome(.leftInTheBox)
    let claudeStatus = await claude.rotateFully()
    XCTAssertEqual(claudeStatus.lastRollback, .inputNotConfirmed)
    XCTAssertEqual(claudeStatus.phase, .rolledBack)
    XCTAssertNil(claudeStatus.wait)

    let codex = try await RotationFixture.make(account: .codexPersonal)
    await codex.control.setWriteOutcome(.leftInTheBox)
    let codexStatus = await codex.rotateFully()
    XCTAssertEqual(codexStatus.lastRollback, .inputNotConfirmed)
    XCTAssertEqual(codexStatus.phase, .awaitingSafePoint)
    XCTAssertEqual(codexStatus.wait, .idleHold("Corc's handoff request is in this session's box. Erase it, and the rotation goes on."))
    await expectEqual(await codex.coordinator.guards.consecutiveFailures, 1)
  }

  func testAUsageLimitOnTheHandoffTurnRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    fixture.turnEnds.setHandoff(.failure(.usageLimit))
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .usageLimit)
  }

  func testAJournalThatRefusesAWriteGetsNoSecondAppend() async throws {  // changedOutside is sticky
    var faulty: FaultJournal?
    let fixture = try await RotationFixture.make { inner in
      let journal = FaultJournal(inner: inner, trigger: "phase.spinningUp", fault: .fail(.changedOutside(path: "/private/tmp/x/lineage.log")))
      faulty = journal
      return journal
    }
    let status = await fixture.rotateFully()
    XCTAssertNotNil(status.automationOff)
    XCTAssertEqual(faulty?.appendsSinceTrigger, 1)
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)
    let released = await fixture.log.contains("release#1")
    XCTAssertTrue(released)
  }

  func testAnUnusableJournalTurnsAutomationOff() async throws {
    let journal = InMemoryEventJournal()
    try await journal.append(stream: .lineage, expectedRevision: 0, commandID: UUID(), events: [Data("not json".utf8)])
    let log = EventLog()
    let launcher = FakeLauncher(log: log)
    let agent = AgentID()
    let coordinator = RotationCoordinator(agent: agent, environment: RotationEnvironment(
      store: LineageStore(journal: journal), arbiter: AgentAutomationArbiter(agent: agent), control: FakeControl(log: log),
      launcher: launcher, turnEnds: FakeTurnEnds(launcher: launcher), archive: FakeArchive(),
      collector: FakeCollector(input: HandoffBuilderInput(entries: [])), messages: FakeMessages(log: log), clock: ManualClock()))
    let loaded = await coordinator.load(expectingHistory: true)
    XCTAssertNotNil(loaded.automationOff)
    let observed = await coordinator.observe(RotationObservation(
      agent: AgentRef(agentID: agent, generation: .first), reading: nil, input: .contextExhausted))
    XCTAssertEqual(observed.phase, .nominal)
    XCTAssertNotNil(observed.automationOff)
    let entries = await log.entries
    XCTAssertEqual(entries, [])
  }

  private func waitForSleeper(_ clock: ManualClock) async throws {
    for _ in 0..<400 where clock.sleeperCount == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertGreaterThan(clock.sleeperCount, 0)
  }
}

/// A successor's model name: "opus[1m]" is a real value the journal takes; a name a CLI would read as
/// a flag never starts a rotation, and never shows as a lost cutover.
final class SuccessorIdentityTests: XCTestCase {
  func testOpus1MIsALegalSuccessorModel() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    await fixture.coordinator.rotate(to: RotationFixture.account, model: "opus[1m]", reason: .owner, handoff: .agentWritten)
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
    let successor = try await unwrap(try await fixture.lineage().active)
    XCTAssertEqual(successor.start.model, "opus[1m]")
    XCTAssertEqual(successor.start.reason, .rotation)
  }

  func testAModelNameTheJournalRefusesIsNotALostCutover() async throws {
    for model in ["-p", "/bin/sh", ""] {
      let fixture = try await RotationFixture.make()
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      await fixture.coordinator.rotate(to: .codexPersonal, model: model, reason: .owner, handoff: .agentWritten)
      let status = await fixture.coordinator.waitForRun()
      guard case .invalidSuccessorIdentity(let detail) = status.lastRollback else {
        XCTFail("model \(model): expected invalidSuccessorIdentity, got \(String(describing: status.lastRollback))")
        continue
      }
      XCTAssertTrue(detail.contains("model name"))
      let writes = await fixture.control.writes.count
      let launches = await fixture.launcher.requests.count
      XCTAssertEqual(writes, 0, "no handoff is asked for")
      XCTAssertEqual(launches, 0)
      try await expectEqual(try await fixture.lineage().activeGeneration, .first)
      try await expectNil(try await fixture.lineage().rotation)
    }
  }

  /// ⟲ C0b delta 9: a successor the launcher refuses up front (a Codex folder its config does not trust)
  /// stops the rotation before anything happens — no hold, no handoff request typed, no launch, nothing
  /// in the journal — with the launcher's reason.
  func testALaunchRefusedUpFrontTypesAndStartsNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.launcher.setRefusal("Open this folder once in Codex first.")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
    await fixture.coordinator.rotate(to: .codexPersonal, model: "gpt-6-luna", reason: .owner, handoff: .agentWritten)
    let status = await fixture.coordinator.waitForRun()

    XCTAssertEqual(status.lastRollback, .successorDidNotStart("Open this folder once in Codex first."))
    let writes = await fixture.control.writes.count
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(writes, 0, "no handoff is asked for")
    XCTAssertEqual(launches, 0)
    let entries = await fixture.log.entries
    XCTAssertFalse(entries.contains { $0.hasPrefix("hold") }, "the predecessor was held")
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
    try await expectNil(try await fixture.lineage().rotation)
  }

  func testTheIdentityProbeUsesTheJournalsOwnRule() {
    func problem(_ model: String) -> String? {
      RotationCoordinator.successorIdentityProblem(RotationTarget(account: .claudePersonal, model: model))
    }
    XCTAssertNil(problem("opus"))
    XCTAssertNil(problem("opus[1m]"))
    XCTAssertNil(problem("gpt-6-sol"))
    XCTAssertNotNil(problem("-p"))
    XCTAssertNotNil(problem("/x"))
  }
}
