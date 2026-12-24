import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// I1, I2, I4, I5, I7, I8 — the 09-07 invariants on the real lineage journal (S3 #1). This class runs
/// them on `InMemoryEventJournal`; `RotationInvariantFileJournalTests` runs the same tests on
/// `FileEventJournal`. The five 09-07 mutations each turn one of these red: two cutover winners (I1),
/// early repoint (I2), unsafe-point start (I4), pause after cutover (I7), recover as a no-op (I8).
class RotationInvariantTests: XCTestCase {
  var journalKind: JournalKind { .memory }
  private var scratch: ScratchFolder?

  override func setUpWithError() throws {
    scratch = journalKind == .file ? try ScratchFolder() : nil
  }

  override func tearDown() {
    scratch?.remove()
  }

  func makeFixture() async throws -> RotationFixture {
    try await RotationFixture.make(journal: journalKind, scratch: scratch)
  }

  // MARK: I1 — one active generation

  func testOnlyOneOfTwoContendersCutsOver() async throws {
    let fixture = try await makeFixture()
    let (contender, contenderLauncher, contenderControl, contenderLog) = await fixture.contender()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())  // the first run waits at awaitingReady

    await contender.observe(fixture.observation(fraction: 0.95))
    let lost = await contender.waitForRun()
    fixture.turnEnds.release.signal()
    let won = await fixture.coordinator.waitForRun()

    XCTAssertEqual(won.phase, .rotated)
    XCTAssertEqual(lost.phase, .rolledBack)
    XCTAssertEqual(lost.lastRollback, .lostCutover)
    let contenderLaunches = await contenderLauncher.requests.count
    XCTAssertEqual(contenderLaunches, 0)
    // It joined nothing: it wrote no lineage event, typed nothing and held nothing (#6). It only asked
    // whether the pane held a draft (review-f3a S1), which changes nothing.
    let contenderWrites = await contenderControl.writes.count
    XCTAssertEqual(contenderWrites, 0)
    await expectEqual(await contenderLog.entries, ["draft#1"])
    let reasons = try await fixture.journal.read(stream: .lineage, after: 0)
      .compactMap { try? LineageEvent.decode($0.payload, revision: $0.revision).kindName }
      .filter { $0.hasPrefix("phase.reason.") || $0 == "phase.requestingHandoff" || $0 == "rolledBack" }
    XCTAssertEqual(reasons, ["phase.reason.context", "phase.requestingHandoff"])
    let cutovers = await fixture.log.count(prefix: "journal:cutoverWon")
    XCTAssertEqual(cutovers, 1)
    let movedMessages = await fixture.log.count(prefix: "messages.cutoverWon")
    XCTAssertEqual(movedMessages, 1)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, fixture.second.generation)
    XCTAssertEqual(lineage.generations.count, 2)
  }

  func testACutoverTheJournalDidNotRecordIsNoWin() async throws {
    let fixture = try await RotationFixture.make(journal: journalKind, scratch: scratch) {
      FaultJournal(inner: $0, trigger: "cutoverWon", fault: .drop)
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .lostCutover)
    let moved = await fixture.log.contains("messages.cutoverWon")
    let adopted = await fixture.log.contains("adopt#2")
    let predecessorEnded = await fixture.log.contains("end#1")
    XCTAssertFalse(moved)
    XCTAssertFalse(adopted)
    XCTAssertFalse(predecessorEnded)
  }

  // MARK: Conflict retries (S0 final: commandReused)

  func testAConflictRetryResendsTheSameChangesUnderTheSameID() async throws {
    var interleaving: InterleavingJournal?
    let fixture = try await RotationFixture.make(journal: journalKind, scratch: scratch) { inner in
      // Another writer advances the rotation's phase right before our `paused` append.
      let journal = InterleavingJournal(
        inner: inner, trigger: "phase.paused",
        other: [.rotationPhase(phase: RotationPhase.awaitingReady.rawValue, successor: try! Generation.first.next())])
      interleaving = journal
      return journal
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    XCTAssertNil(status.automationOff)  // no commandReused, no journal failure
    let kinds = try await XCTUnwrap(interleaving).kinds()
    XCTAssertEqual(kinds.filter { $0 == "phase.paused" }.count, 1)  // written once
    XCTAssertEqual(kinds.filter { $0 == "phase.awaitingReady" }.count, 2)  // ours and the other writer's
    XCTAssertEqual(kinds.filter { $0 == "cutoverWon" }.count, 1)
  }

  func testAConflictWhoseRetryNoLongerFitsIsRefusedAndNeverWritten() async throws {
    var interleaving: InterleavingJournal?
    let fixture = try await RotationFixture.make(journal: journalKind, scratch: scratch) { inner in
      // Another writer starts generation 2 right before ours.
      let start = GenerationStart(
        generation: try! Generation.first.next(), reason: .rotation, account: RotationFixture.account,
        model: RotationFixture.model, conversation: nil)
      let journal = InterleavingJournal(inner: inner, trigger: "phase.spinningUp", other: [.generationStarted(start)])
      interleaving = journal
      return journal
    }
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.lastRollback, .lostCutover)
    XCTAssertNil(status.automationOff)
    let launches = await fixture.launcher.requests.count
    XCTAssertEqual(launches, 0)
    let kinds = try await XCTUnwrap(interleaving).kinds()
    XCTAssertEqual(kinds.filter { $0 == "generationStarted" }.count, 2)  // generation 1 and the other writer's 2
    XCTAssertEqual(kinds.filter { $0 == "phase.spinningUp" }.count, 0)
  }

  // MARK: I2 — messages move only with the won cutover

  func testMessagesMoveOnlyAfterTheCutoverIsWritten() async throws {
    let fixture = try await makeFixture()
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    let cutover = try await unwrap(await fixture.log.index(of: "journal:cutoverWon"))
    let moved = try await unwrap(await fixture.log.index(of: "messages.cutoverWon"))
    XCTAssertLessThan(cutover, moved)
  }

  func testRollbackLeavesMessagesWithThePredecessor() async throws {
    let fixture = try await makeFixture()
    fixture.turnEnds.setFirst(.reply("I read it."))  // no readiness nonce
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rolledBack)
    let moved = await fixture.log.contains("messages.cutoverWon")
    XCTAssertFalse(moved)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, .first)
  }

  // MARK: I4 — never start at an unsafe point

  func testNoRotationStartsWithoutAPositiveAtPromptVerdict() async throws {
    let fixture = try await makeFixture()
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("agent is working")))
    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .notAtPrompt("agent is working"))
    await fixture.coordinator.waitForRun()
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 0)
    let held = await fixture.log.contains("hold#1")
    XCTAssertFalse(held)
    await expectNil(await fixture.arbiter.current)
  }

  func testBackgroundProcessesHoldUntilRotateAnyway() async throws {
    let fixture = try await makeFixture()
    let build = ProtectedOperation(kind: .process, name: "xcodebuild", pid: 4242)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [build]))
    XCTAssertEqual(held.wait, .backgroundProcesses([build]))
    let writes = await fixture.control.writes.count
    XCTAssertEqual(writes, 0)

    await fixture.coordinator.observe(fixture.observation(fraction: 0.80, owner: .rotateAnyway, protected: [build]))
    let status = await fixture.coordinator.waitForRun()
    XCTAssertEqual(status.phase, .rotated)
  }

  // MARK: I5 — the predecessor releases last

  func testPredecessorKeepsAuthorityWhenTheSuccessorNeverConfirms() async throws {
    let fixture = try await makeFixture()
    fixture.turnEnds.setFirst(.reply("Hello! How can I help?"))
    // A staged end can return while its tree stays up for Git. The hold must lift even then.
    await fixture.control.setEndsSucceed(false)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertEqual(status.lastRollback, .successorNotConfirmed)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, .first)
    XCTAssertNil(lineage.rotation)
    let ended = await fixture.log.contains("end#2")
    let released = await fixture.log.contains("release#1")
    let predecessorEnded = await fixture.log.contains("end#1")
    XCTAssertTrue(ended)
    XCTAssertTrue(released)
    XCTAssertFalse(predecessorEnded)
    let heldAt = await fixture.log.index(of: "hold#1")
    let endedAt = await fixture.log.index(of: "end#2")
    let releasedAt = await fixture.log.index(of: "release#1")
    let holdIndex = try await unwrap(heldAt)
    let endIndex = try await unwrap(endedAt)
    let releaseIndex = try await unwrap(releasedAt)
    XCTAssertLessThan(holdIndex, endIndex)
    XCTAssertLessThan(endIndex, releaseIndex)
    XCTAssertEqual(lineage.record(of: fixture.second.generation)?.status, .rolledBack)
    // `end#2` returned false: the fresh tree is still running for protected work. The rotation
    // lease is nevertheless gone, so a queued message may take the predecessor now.
    guard case .granted(let delivery) = await fixture.arbiter.acquire(.delivery) else {
      return XCTFail("predecessor delivery stayed held after deferred successor end")
    }
    await fixture.arbiter.release(delivery)
  }

  // MARK: I7 — frozen before the flip

  func testHoldStartsAtTheHandoffRequestAndInputLocksBeforeTheFlip() async throws {
    let fixture = try await makeFixture()
    await fixture.rotateFully()
    let hold = try await unwrap(await fixture.log.index(of: "hold#1"))
    let request = try await unwrap(await fixture.log.index(of: "write#1"))
    let lock = try await unwrap(await fixture.log.index(of: "lock#1"))
    let cutover = try await unwrap(await fixture.log.index(of: "journal:cutoverWon"))
    XCTAssertLessThan(hold, request)
    XCTAssertLessThan(lock, cutover)
    let phases = await fixture.coordinator.phaseHistory
    XCTAssertEqual(
      phases,
      [.requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring, .rotated])
  }

  func testPredecessorActivityAfterTheCaptureRollsBack() async throws {
    let fixture = try await makeFixture()
    fixture.turnEnds.setFirst(.waitForRelease)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    await expectTrue(await fixture.turnEnds.entered.wait())
    await fixture.coordinator.activity(.turnStarted(prompt: "fix the build"), of: fixture.first)
    // No record says Claude started it within the record wait: it was typed (review-cl3b SHOULD-2).
    let isWaiting = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.ownTurnRecordWait)
    XCTAssertTrue(isWaiting, "the rollback never waited for the record")
    let ended = await fixture.runEnd()
    let status = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(status.phase, .rolledBack)
    XCTAssertEqual(status.lastRollback, .youTyped)
    let lineage = try await fixture.lineage()
    XCTAssertEqual(lineage.activeGeneration, .first)
    let cutover = await fixture.log.contains("journal:cutoverWon")
    XCTAssertFalse(cutover)
  }

  // MARK: I8 — retirement recovers

  func testRecoveryEndsAPredecessorThatOutlivedTheCutover() async throws {
    let fixture = try await makeFixture()
    await fixture.control.setEndsSucceed(false)  // the predecessor survives retire (or the app died)
    let status = await fixture.rotateFully()
    XCTAssertEqual(status.phase, .rotated)
    let retiredBefore = await fixture.log.contains("journal:retired.1")
    XCTAssertFalse(retiredBefore)

    let recoveryControl = FakeControl(log: fixture.log)
    let outcome = await RotationRecovery(store: fixture.store, control: recoveryControl, clock: fixture.clock).recover()
    guard case .recovered(let agent) = outcome else { return XCTFail("expected recovered, got \(outcome)") }
    let ended = await recoveryControl.endedProcesses
    XCTAssertEqual(ended, [RotationFixture.firstProcess])
    XCTAssertEqual(agent.ended, [.first])
    XCTAssertEqual(agent.active?.generation, fixture.second.generation)
    XCTAssertEqual(agent.active?.conversation, ConversationID("conv-2"))
    let retired = await fixture.log.contains("journal:retired.1")
    XCTAssertTrue(retired)
  }
}

final class RotationInvariantFileJournalTests: RotationInvariantTests {
  override var journalKind: JournalKind { .file }
}
