import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-f3 round 3 (F3 polish, rotation safety), each revert-checked.
final class ReviewF3Round3Tests: XCTestCase {
  // MARK: N1 — never retire a pane with an unsent draft (CT-76)

  /// ⟲ review-f3a S1: a draft in the predecessor when the run begins stops it before anything is held,
  /// typed or launched — a full session's built handoff, which needs no prompt, included.
  func testADraftWhenTheRunBeginsLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentDraft(true)

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .unsentDraft)
    XCTAssertEqual(
      status.lastRollback?.description,
      "You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.")
    await expectEqual(await fixture.launcher.requests.count, 0, "a fresh session launched over the draft")
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("hold#1") || log.contains("write#1") || log.contains("end#1"), "\(log)")
  }

  /// ⟲ review-f3a S1, its probe A: a full session with a draft — three Start Fresh Session clicks launch
  /// nothing (each was a wasted kickoff turn before).
  func testStartFreshSessionOverADraftLaunchesNothing() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentDraft(true)
    let askFirst = RotationTrigger(minimumNotice: 0, mode: .askFirst)

    for _ in 0..<3 {
      await fixture.coordinator.observe(
        fixture.observation(input: .contextExhausted, owner: .startFreshSession, settings: askFirst))
      _ = await fixture.coordinator.waitForRun()
    }

    await expectEqual(await fixture.launcher.requests.count, 0)
    await expectEqual(await fixture.coordinator.status.lastRollback, .unsentDraft)
  }

  /// ⟲ A draft A9 never saw (typed after the answer to the predecessor's own dialog, say) that comes after
  /// the run began is still in the predecessor at `paused`: the rotation rolls back. The predecessor is
  /// never ended; the successor is; the lock and hold lift.
  func testADraftAtThePausedPointRollsTheRotationBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueDraftAnswers([false, true])

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .unsentDraft)
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired with the draft: \(log)")
    XCTAssertTrue(log.contains("end#2"), "the successor ends: \(log)")
    XCTAssertTrue(log.contains("unlock#1") && log.contains("release#1"), "\(log)")
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  /// The last draft question comes after the input lock, so no key lands after the answer.
  func testTheDraftIsAskedAfterTheInputLocks() async throws {
    let fixture = try await RotationFixture.make()

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.phase, .rotated)
    let log = await fixture.log.entries
    let lock = try XCTUnwrap(log.firstIndex(of: "lock#1"), "\(log)")
    let draft = try XCTUnwrap(log.lastIndex(of: "draft#1"), "\(log)")
    XCTAssertLessThan(lock, draft)
  }

  /// ⟲ The draft is the owner's own input: no failure, and automatic rotation waits for Try Again, as for
  /// "You typed" — no loop of fresh sessions while the draft sits there.
  func testADraftStopsAutomaticRotationUntilTryAgain() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentDraft(true)
    await fixture.rotateFully()
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)

    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))

    XCTAssertEqual(held.wait, .stoppedByYourInput)
    await expectEqual(await fixture.launcher.requests.count, 0, "no successor")
  }

  /// ⟲ review-f3a L4: once the draft went (the pane is at its prompt with no draft hold), the hold says
  /// "You typed", not "isn't sent".
  func testASentDraftNoLongerReadsUnsent() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.setUnsentDraft(true)
    await fixture.rotateFully()

    let drafting = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("you typed")))
    XCTAssertEqual(drafting.lastRollback, .unsentDraft)
    let sent = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))

    XCTAssertEqual(sent.lastRollback, .youTyped)
    XCTAssertEqual(sent.wait, .stoppedByYourInput)
  }

  /// ⟲ review-f3a delta S3: the status says when the session's last turn hit its usage limit, so the pane
  /// never tells a limited session it "keeps working".
  func testTheStatusSaysWhenTheSessionIsLimitBlocked() async throws {
    let fixture = try await RotationFixture.make()

    let blocked = await fixture.coordinator.observe(fixture.observation(input: .limitBlocked))
    let free = await fixture.coordinator.observe(fixture.observation())

    XCTAssertTrue(blocked.isLimitBlocked)
    XCTAssertFalse(free.isLimitBlocked)
  }

  // MARK: MF1 — input during the cutover's awaits still rolls back (A9)

  /// ⟲ review-f3a MF1, its probe: a key reaches the coordinator while it looks at the predecessor's
  /// processes (the actor is reentrant). The rotation rolls back; the predecessor is never retired.
  func testInputDuringTheCutoverRescanStillRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let predecessor = fixture.first
    await fixture.control.setOnScan(1) { await coordinator.activity(.userInput, of: predecessor) }

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback, .youTyped)
    await expectEqual(await fixture.log.contains("end#1"), false, "retired mid-input")
    await expectEqual(await fixture.log.count(prefix: "journal:cutoverWon"), 0)
  }

  /// ⟲ The same for a turn that starts during the last look, right before the switch. With no record that
  /// Claude started it within the record wait, it was typed (review-cl3b SHOULD-2).
  func testInputDuringTheSecondScanStillRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let predecessor = fixture.first
    await fixture.control.setOnScan(2) { await coordinator.activity(.turnStarted(prompt: "fix the build"), of: predecessor) }

    await coordinator.observe(fixture.observation(fraction: 0.95))
    let isWaiting = await fixture.clock.advanceWhenSleeping(by: RotationCoordinator.ownTurnRecordWait)
    let ended = await fixture.runEnd()
    let status = try XCTUnwrap(ended, "the run never ended")

    XCTAssertTrue(isWaiting, "the rollback never waited for the record")
    XCTAssertEqual(status.lastRollback, .youTyped)
    await expectEqual(await fixture.log.contains("end#1"), false, "retired mid-turn")
    await expectEqual(await fixture.log.count(prefix: "journal:cutoverWon"), 0)
  }

  // MARK: B3 — a process nobody named is never stopped

  private let build = ProtectedOperation(kind: .process, name: "npm", pid: 4242)
  private let server = ProtectedOperation(kind: .process, name: "node", pid: 5151)

  /// ⟲ Rotate Anyway passes only what the banner named when Chase clicked. A process born between the
  /// banner and the click is in the click's scan, but not overridden: the banner names it and asks again.
  func testRotateAnywayPassesOnlyWhatTheBannerNamed() async throws {
    let fixture = try await RotationFixture.make()
    let shown = await fixture.coordinator.observe(fixture.observation(fraction: 0.80, protected: [build]))
    XCTAssertEqual(shown.wait, .backgroundProcesses([build]))

    let asked = await fixture.coordinator.observe(
      fixture.observation(fraction: 0.80, owner: .rotateAnyway, protected: [build, server]))
    _ = await fixture.coordinator.waitForRun()

    XCTAssertEqual(asked.wait, .backgroundProcesses([server]), "the unnamed server passed with the click")
    await expectEqual(await fixture.control.writtenLines, [])
    let named = await fixture.coordinator.observe(
      fixture.observation(fraction: 0.80, owner: .rotateAnyway, protected: [build, server]))
    XCTAssertNotEqual(named.wait, .backgroundProcesses([server]), "the second click names it")
    _ = await fixture.coordinator.waitForRun()
  }

  /// ⟲ A process the predecessor started during its handoff turn holds the cutover: seen in two scans 2 s
  /// apart and never named, it sends the rotation back to the safe point, whose banner names it. Nothing
  /// is retired; the fresh session ends; it is no failure.
  func testAProcessBornDuringTheHandoffGoesBackToTheSafePoint() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[build], [build]])

    async let advanced = fixture.clock.advanceWhenSleeping(by: 2)
    let ended = await fixture.rotateFullyWithin(fraction: 0.80)
    let didAdvance = await advanced
    XCTAssertTrue(didAdvance, "the run never waited between its two scans")
    let status = try XCTUnwrap(ended, "the run never ended")

    XCTAssertEqual(status.phase, .awaitingSafePoint)
    XCTAssertEqual(status.wait, .backgroundProcesses([build]))
    XCTAssertNil(status.lastRollback, "a hold, not a failure banner")
    let log = await fixture.log.entries
    XCTAssertFalse(log.contains("end#1"), "the predecessor was retired with its unnamed process: \(log)")
    XCTAssertTrue(log.contains("end#2") && log.contains("unlock#1"), "\(log)")
    await expectEqual(await fixture.coordinator.guards.consecutiveFailures, 0)
    try await expectEqual(try await fixture.lineage().activeGeneration, .first)
  }

  /// Named at the banner after it, the process passes: the next rotation retires it.
  func testOnceNamedTheProcessNoLongerHoldsTheCutover() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[build], [build]])
    async let advanced = fixture.clock.advanceWhenSleeping(by: 2)
    let first = await fixture.rotateFullyWithin(fraction: 0.80)
    _ = await advanced
    XCTAssertNotNil(first, "the first run never ended")
    await fixture.control.queueBackgroundScans([[build]])

    await fixture.coordinator.observe(fixture.observation(fraction: 0.80, owner: .rotateAnyway, protected: [build]))
    let isRotated = await waitUntil { fixture.statuses.all.last?.phase == .rotated }

    XCTAssertTrue(isRotated, "the named process held the cutover")
    fixture.clock.advance(by: 2)  // frees a run that waited anyway
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    await expectTrue(await fixture.log.contains("end#1"))
  }

  /// ⟲ review-f3 round 3 N3 at the cutover: a process seen in one scan only (a status-line run, by
  /// another pid in the second) holds nothing.
  func testAProcessSeenInOneScanOnlyDoesNotHoldTheCutover() async throws {
    let fixture = try await RotationFixture.make()
    let statusLine = ProtectedOperation(kind: .process, name: "node", pid: 900)
    let nextRun = ProtectedOperation(kind: .process, name: "node", pid: 901)
    await fixture.control.queueBackgroundScans([[statusLine], [nextRun]])

    async let advances = fixture.clock.advanceEachWait(by: 2, times: 2)
    let ended = await fixture.rotateFullyWithin(fraction: 0.80)
    _ = await advances

    XCTAssertEqual(ended?.phase, .rotated)
  }

  /// A cancel during the wait between the scans ends it at once.
  func testCancelDuringTheRescanRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[build], [build]])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
    let isSleeping = await waitUntil { fixture.clock.hasSleeper(dueWithin: ProtectedOperation.heldAfter) }
    XCTAssertTrue(isSleeping)

    let coordinator = fixture.coordinator
    Task { await coordinator.interrupt(.cancelled) }

    let isRolledBack = await waitUntil { fixture.statuses.all.last?.phase == .rolledBack }
    XCTAssertTrue(isRolledBack, "the cancel waited for the clock")
    await expectEqual(await fixture.log.count(prefix: "scan#"), 1)
    fixture.clock.advance(by: 2)
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
  }

  // MARK: B6 — plain words, never a case name

  private enum NamelessFailure: Error {
    case noTranscript
  }

  private struct WordedFailure: Error, LocalizedError {
    var errorDescription: String? { "the session's transcript isn't known yet" }
  }

  /// ⟲ A collector error with no words of its own never shows its case name; one with words shows them.
  func testAHandoffThatCantBeBuiltSaysSoInPlainWords() async throws {
    let nameless = try await RotationFixture.make(collector: FailingCollector(error: NamelessFailure.noTranscript))
    await nameless.coordinator.observe(nameless.observation(input: .contextExhausted, owner: .startFreshSession))
    let plain = await nameless.coordinator.waitForRun()
    XCTAssertEqual(plain.lastRollback?.description, "Corc couldn't build a handoff")

    let worded = try await RotationFixture.make(collector: FailingCollector(error: WordedFailure()))
    await worded.coordinator.observe(worded.observation(input: .contextExhausted, owner: .startFreshSession))
    let said = await worded.coordinator.waitForRun()
    XCTAssertEqual(said.lastRollback?.description, "Corc couldn't build a handoff (the session's transcript isn't known yet)")
  }

  /// ⟲ The same for a handoff that can't be saved: a system error's own words, its last period dropped.
  func testAHandoffThatCantBeSavedSaysSoInPlainWords() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.archive.setFailure("noSpace")

    let status = await fixture.rotateFully()

    XCTAssertEqual(status.lastRollback?.description, "the handoff couldn't be saved")
    XCTAssertEqual(
      RotationRollback.handoffNotSaved("The disk is full.").description, "the handoff couldn't be saved (The disk is full)")
  }

  /// ⟲ Which errors have words: AgentStateCore's plain descriptions, a `LocalizedError`'s, the system's;
  /// never an enum's case name.
  func testOnlyErrorsWithWordsOfTheirOwnAreQuoted() {
    XCTAssertNil(RotationCoordinator.plainWords(NamelessFailure.noTranscript))
    XCTAssertNil(RotationCoordinator.plainWords(FakeError("noSpace")), "a description alone is no promise of plain words")
    XCTAssertEqual(RotationCoordinator.plainWords(WordedFailure()), "the session's transcript isn't known yet")
    XCTAssertEqual(
      RotationCoordinator.plainWords(JournalError.commandReused),
      "A write reused the id of an earlier, different write, so it was refused.")
    XCTAssertEqual(RotationCoordinator.plainWords(AgentIdentityError.generationOverflow), "This agent has used every generation number.")
    let system = RotationCoordinator.plainWords(CocoaError(.fileWriteNoPermission))
    XCTAssertNotNil(system)
    XCTAssertFalse(system?.contains("fileWriteNoPermission") ?? true, system ?? "")
    XCTAssertEqual(RotationRollback.journal(RotationCoordinator.unknownError).description, RotationCoordinator.unknownError)
  }

  // MARK: S2 — no process born in the cutover's looks passes unnamed

  /// ⟲ review-f3a S2 hole 1: the first look is empty, and a process is born after it. The last look,
  /// right before the switch, finds it; seen again 2 s later, it is named and nothing is stopped.
  func testAProcessBornAfterAnEmptyFirstLookIsNamed() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[], [build], [build]])

    async let advances = fixture.clock.advanceEachWait(by: 2, times: 1)
    let ended = await fixture.rotateFullyWithin(fraction: 0.80)
    let made = await advances

    XCTAssertEqual(made, 1)
    let status = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(status.wait, .backgroundProcesses([build]))
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.count(prefix: "journal:cutoverWon"), 0)
  }

  /// ⟲ review-f3a S2 hole 2: a process first seen in the second look (a new pid) gets a wait of its own;
  /// seen again, it is named.
  func testANewProcessInTheSecondLookGetsItsOwnWait() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[build], [server], [server]])

    async let advances = fixture.clock.advanceEachWait(by: 2, times: 2)
    let ended = await fixture.rotateFullyWithin(fraction: 0.80)
    let made = await advances

    XCTAssertEqual(made, 2)
    let status = try XCTUnwrap(ended, "the run never ended")
    XCTAssertEqual(status.wait, .backgroundProcesses([server]))
    await expectEqual(await fixture.log.contains("end#1"), false)
  }

  /// ⟲ review-f3a delta MF-1, its churn probe: Rotate Anyway passed a watcher that starts a new child every
  /// second, so every look shows a pid never seen before. Those hold nothing (N3's rule): one handoff,
  /// one fresh session — never a loop of runs, each with its own handoff turn and kickoff.
  func testAWatchersNewChildInEveryLookNeverLoops() async throws {
    let fixture = try await RotationFixture.make()
    let rounds = RotationCoordinator.processLookRounds
    let looks = (0..<(2 * (rounds + 1))).map { [ProtectedOperation(kind: .process, name: "sleep", pid: Int32(900 + $0))] }
    await fixture.control.queueBackgroundScans(looks)

    async let advances = fixture.clock.advanceEachWait(by: 2, times: 2 * rounds)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    let first = await fixture.runEnd()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1))
    _ = await fixture.runEnd()
    _ = await advances

    XCTAssertEqual(first?.phase, .rotated, "the watcher's children sent the run back")
    await expectEqual(await fixture.launcher.requests.count, 1, "a second fresh session")
    let intoPredecessor = await fixture.control.writes.filter { $0.1 == fixture.first }.count
    XCTAssertEqual(intoPredecessor, 1, "a second handoff request")
  }

  /// ⟲ review-f3a delta MF-2: the last look runs while the phase is still `paused`, so the pane offers
  /// Cancel through every wait; `cutover` comes only right before the switch.
  func testTheLastLookRunsBeforeTheCutoverPhase() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let seen = RunEnd()
    await fixture.control.setOnScan(2) { seen.set(await coordinator.status) }

    let ended = await fixture.rotateFullyWithin()

    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(seen.status?.phase, .paused, "the last look ran with Cancel hidden")
    let phases = await coordinator.phaseHistory
    XCTAssertEqual(Array(phases.suffix(4)), [.paused, .cutover, .retiring, .rotated])
  }

  // MARK: S3 — an owner's Rotate Now sent back by B3 is kept

  /// ⟲ review-f3a S3 (mutant M20): Rotate Now below every trigger, sent back to the safe point by a process
  /// born in the handoff, still waits on that process — it is not dropped.
  func testAnOwnersRotateNowSentBackByAProcessStillWaits() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueBackgroundScans([[build], [build]])
    async let advances = fixture.clock.advanceEachWait(by: 2, times: 1)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.1, owner: .rotateNow))
    let ended = await fixture.runEnd()
    _ = await advances
    XCTAssertNotNil(ended, "the run never ended")

    let next = await fixture.coordinator.observe(fixture.observation(fraction: 0.1, protected: [build]))

    XCTAssertEqual(next.wait, .backgroundProcesses([build]), "the owner's Rotate Now vanished")
  }

  // MARK: L6 — a stuck process read never holds the lock for good

  /// ⟲ review-f3a L6: the look at the predecessor's processes doesn't answer: at its deadline the rotation
  /// rolls back, the input lock lifts, and nothing is stopped.
  func testAStuckProcessReadRollsBack() async throws {
    let fixture = try await RotationFixture.make()
    let gate = Beacon()
    await fixture.control.setScanGate(gate)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.80))
    let isReading = await waitUntil { fixture.clock.hasSleeper(dueWithin: RotationCoordinator.processReadDeadline) }
    XCTAssertTrue(isReading)

    fixture.clock.advance(by: RotationCoordinator.processReadDeadline)
    let isRolledBack = await waitUntil { fixture.statuses.all.last?.phase == .rolledBack }
    gate.signal()

    XCTAssertTrue(isRolledBack, "the stuck read held the rotation")
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.lastRollback, .processesUnreadable)
    let log = await fixture.log.entries
    XCTAssertTrue(log.contains("unlock#1"), "\(log)")
    XCTAssertFalse(log.contains("end#1"), "\(log)")
  }

  // MARK: N2 — a full window needs the percent to agree

  private func reading(fraction: Double?, used: Int = 200_000, window: Int = 200_000) -> RotationReading {
    RotationReading(
      generation: .first, fraction: fraction, usedTokens: used, windowTokens: window, confidence: .exact,
      source: .statusLine, isAfterLastTurnEnd: true)
  }

  /// ⟲ Tokens at the window with an exact 5% is a forged line: no full context.
  func testTokensAtTheWindowWithALowPercentAreNoFullWindow() {
    XCTAssertFalse(reading(fraction: 0.05).showsFullWindow(of: .first), "a forged 5% read as a full context")
    XCTAssertFalse(reading(fraction: 0.94).showsFullWindow(of: .first))
    XCTAssertTrue(reading(fraction: 0.95).showsFullWindow(of: .first), "95% agrees")
    XCTAssertTrue(reading(fraction: nil).showsFullWindow(of: .first), "tokens alone, with no percent")
    XCTAssertFalse(reading(fraction: 1.0, used: 199_999).showsFullWindow(of: .first), "tokens still decide")
  }

  /// ⟲ Through the coordinator: the forged line starts no built-handoff rotation.
  func testAForgedFullLineStartsNoRotation() async throws {
    let fixture = try await RotationFixture.make()

    let status = await fixture.coordinator.observe(fixture.observation(reading: reading(fraction: 0.05)))
    _ = await fixture.coordinator.waitForRun()

    XCTAssertFalse(status.isContextFull)
    XCTAssertEqual(status.phase, .nominal)
    await expectEqual(await fixture.launcher.requests.count, 0)
  }
}
