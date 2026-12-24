@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// review-cl3b SHOULD-2 (V1j delta 1, Claude Code 2.1.296): a cron or `/loop` fire, or an auto-continuation,
/// looks typed at its `UserPromptSubmit` — the fold reports `.turnStarted(prompt: "")` — and its transcript
/// record (`turnOrigin` "scheduled" or "auto_continuation") lands about 0.1 s later, when the fold reports
/// `.backgroundTaskTurnStarted`: in the same drain or a later one (0 of 8 live fires came record first). The
/// run stops at the line, as before. What the line was — Claude's own turn or the owner's — waits up to
/// `ownTurnRecordWait` for that record before anything is written that the pane or the guards show. Before,
/// the line's "You typed" won (first wins), stuck until Try Again and blamed the owner.
final class ScheduledTurnTests: XCTestCase {
  /// A cron fire's line as the fold reports it: its prompt has no markers.
  private let cronLine = AgentActivity.turnStarted(prompt: "")
  /// Its transcript record (`turnOrigin` "scheduled") as the fold reports it.
  private let cronRecord = AgentActivity.backgroundTaskTurnStarted
  private let recordWait = RotationCoordinator.ownTurnRecordWait

  /// A run in its handoff turn: the request typed, the reply not in yet, the predecessor held. With `target`,
  /// the run is the owner's move to that account (Rotate To…), else an automatic rotation on the same account.
  private func runInItsHandoffTurn(
    account: Subscription = RotationFixture.account, to target: Subscription? = nil
  ) async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: account)
    fixture.turnEnds.setHandoff(.waitForRelease)
    if let target {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.10))
      await fixture.coordinator.rotate(to: target, model: "opus", reason: .owner, handoff: .agentWritten)
    } else {
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    }
    let isInTurn = await fixture.turnEnds.entered.wait()
    XCTAssertTrue(isInTurn, "the run never typed its handoff request")
    return fixture
  }

  /// The run's end within 5 s while the manual clock stands still; nil when it waits on that clock. Then the
  /// clock moves on, so no run is left waiting once the test fails.
  private func endWithTheClockStill(_ fixture: RotationFixture) async -> RotationStatus? {
    if let ended = await fixture.runEnd(within: 5) { return ended }
    fixture.clock.advance(by: 60)
    _ = await fixture.runEnd(within: 5)
    return nil
  }

  /// Waits (≤ 10 s) until the rollback has let the predecessor go and waits for the record on the clock.
  private func waitForTheRecordWait(_ fixture: RotationFixture) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if await fixture.log.contains("release#1"), fixture.clock.hasSleeper(dueWithin: recordWait) { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
  }

  /// Nothing the pane or the guards show was written yet: no "You typed", no hold, no count.
  private func assertNothingWrittenYet(_ fixture: RotationFixture, file: StaticString = #filePath, line: UInt = #line) async {
    let guards = await fixture.coordinator.guards
    XCTAssertFalse(guards.isStoppedByUser, "the guard was written before the record could come", file: file, line: line)
    XCTAssertEqual(guards.goalRollbacks, 0, file: file, line: line)
    XCTAssertFalse(
      fixture.statuses.all.contains { $0.lastRollback != nil || $0.wait == .stoppedByYourInput },
      "words were shown before the record could come", file: file, line: line)
  }

  /// Claude's own turn: back to the safe point with the own-turn reason, counted, no banner and no Try Again.
  private func assertClaudesOwnTurn(
    _ status: RotationStatus?, _ fixture: RotationFixture, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(status, "the run waited on the clock: no record decided it", file: file, line: line)
    XCTAssertEqual(status.phase, .awaitingSafePoint, file: file, line: line)
    XCTAssertEqual(status.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description), file: file, line: line)
    XCTAssertNil(status.lastRollback, "a hold, not a banner", file: file, line: line)
    let guards = await fixture.coordinator.guards
    XCTAssertFalse(guards.isStoppedByUser, "no one typed", file: file, line: line)
    XCTAssertEqual(guards.goalRollbacks, 1, "a turn Claude started on its own counts", file: file, line: line)
    XCTAssertTrue(guards.isLastOwnTurnABackgroundTask, file: file, line: line)
    XCTAssertFalse(
      fixture.statuses.all.contains { $0.lastRollback == .youTyped || $0.wait == .stoppedByYourInput },
      "the owner was blamed", file: file, line: line)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, input: .busy("agent is working")))
    XCTAssertNotEqual(held.wait, .stoppedByYourInput, "the stop stuck until Try Again", file: file, line: line)
    await expectEqual(await fixture.launcher.requests.count, 0, "a successor started", file: file, line: line)
  }

  /// The owner's input: "You typed", the guard until Try Again.
  private func assertYouTyped(
    _ status: RotationStatus?, _ fixture: RotationFixture, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let status = try XCTUnwrap(status, "the run never ended", file: file, line: line)
    XCTAssertEqual(status.lastRollback, .youTyped, file: file, line: line)
    let guards = await fixture.coordinator.guards
    XCTAssertTrue(guards.isStoppedByUser, file: file, line: line)
    XCTAssertEqual(guards.goalRollbacks, 0, file: file, line: line)
    let held = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertEqual(held.wait, .stoppedByYourInput, file: file, line: line)
  }

  // MARK: Claude's own turn

  /// ⟲ review-cl3b's probe shape: one drain gives the line and then its record. Claude's own turn, decided at
  /// once (no wait on the clock).
  func testALineAndItsRecordInOneDrainAreClaudesOwnTurn() async throws {
    let fixture = try await runInItsHandoffTurn()

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)

    try await assertClaudesOwnTurn(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ The record a poll later (0.25 s): the run stopped at the line — the hold lifted — and nothing the pane
  /// or the guards show is written until the record says the turn was Claude's own.
  func testARecordAPollLaterMakesTheStopClaudesOwnTurn() async throws {
    let fixture = try await runInItsHandoffTurn()

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    let isWaiting = await waitForTheRecordWait(fixture)
    XCTAssertTrue(isWaiting, "the run never stopped, or never waited for the record")
    await assertNothingWrittenYet(fixture)
    fixture.clock.advance(by: 0.25)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)

    try await assertClaudesOwnTurn(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ The record stamped (read late, from the run's own time) counts the same.
  func testARecordedRecordFromTheRunCounts() async throws {
    let fixture = try await runInItsHandoffTurn()
    let at = fixture.clock.now()

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    await fixture.coordinator.activity(.recorded(cronRecord, at: at), of: fixture.first)

    try await assertClaudesOwnTurn(await endWithTheClockStill(fixture), fixture)
  }

  // MARK: The owner's input

  /// ⟲ No record within the wait: the owner's input after all — "You typed", as before, and the guard. A record
  /// after that changes nothing.
  func testNoRecordWithinTheWaitIsYourInput() async throws {
    let fixture = try await runInItsHandoffTurn()

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    let isWaiting = await waitForTheRecordWait(fixture)
    XCTAssertTrue(isWaiting, "the run never stopped, or never waited for the record")
    await assertNothingWrittenYet(fixture)
    fixture.clock.advance(by: recordWait)

    try await assertYouTyped(await fixture.runEnd(), fixture)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)
    await expectEqual(await fixture.coordinator.guards.isStoppedByUser, true)
  }

  /// ⟲ The record counts only within the wait from the line, also when it comes before the rollback reached
  /// that wait (the rollback held at the hold's release): at 0.5 s Claude's own turn, at 1.5 s the owner's.
  func testOnlyARecordWithinTheWaitCounts() async throws {
    for (after, isClaudes) in [(0.5, true), (1.5, false)] {
      let fixture = try await runInItsHandoffTurn()
      let gate = Beacon()
      await fixture.control.setReleaseGate(gate)

      await fixture.coordinator.activity(cronLine, of: fixture.first)
      let isReleasing = await fixture.control.releasing.wait()
      XCTAssertTrue(isReleasing, "the run never stopped (+\(after) s)")
      fixture.clock.advance(by: after)
      await fixture.coordinator.activity(cronRecord, of: fixture.first)
      await assertNothingWrittenYet(fixture)
      gate.signal()

      let ended = await endWithTheClockStill(fixture)
      if isClaudes {
        try await assertClaudesOwnTurn(ended, fixture)
      } else {
        try await assertYouTyped(ended, fixture)
      }
    }
  }

  /// ⟲ A key before the line: the stop is the owner's, never undone by the record that follows.
  func testAKeyBeforeTheLineIsNeverUndone() async throws {
    let fixture = try await runInItsHandoffTurn()

    await fixture.coordinator.activity(.userInput, of: fixture.first)
    await fixture.coordinator.activity(cronLine, of: fixture.first)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)

    try await assertYouTyped(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ A key after the line, within the wait: the owner's too.
  func testAKeyAfterTheLineIsYourInput() async throws {
    let fixture = try await runInItsHandoffTurn()

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    await fixture.coordinator.activity(.userInput, of: fixture.first)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)

    try await assertYouTyped(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ A Codex prompt comes from its own record: typed, at once — no wait for a record Codex never writes.
  func testACodexPromptIsYourInputAtOnce() async throws {
    let fixture = try await runInItsHandoffTurn(account: .codexPersonal)

    await fixture.coordinator.activity(cronLine, of: fixture.first)

    try await assertYouTyped(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ review-rot2 LOW-2: whose turn may look typed is the predecessor's provider, not the move's target. A
  /// Claude session moving to a Codex account still waits for the record.
  func testAClaudeSessionMovingToCodexWaitsForTheRecord() async throws {
    let fixture = try await runInItsHandoffTurn(account: .claudePersonal, to: .codexPersonal)

    await fixture.coordinator.activity(cronLine, of: fixture.first)
    await fixture.coordinator.activity(cronRecord, of: fixture.first)

    try await assertClaudesOwnTurn(await endWithTheClockStill(fixture), fixture)
  }

  /// ⟲ review-rot2 LOW-2: a Codex session moving to a Claude account is typed at once, with no wait.
  func testACodexSessionMovingToClaudeIsYourInputAtOnce() async throws {
    let fixture = try await runInItsHandoffTurn(account: .codexPersonal, to: .claudePersonal)

    await fixture.coordinator.activity(cronLine, of: fixture.first)

    try await assertYouTyped(await endWithTheClockStill(fixture), fixture)
  }

  // MARK: The own-turn hold (CT-117)

  /// ⟲ A cron fire's rollback and a background task's count together: the second in a row holds every
  /// rotation until Try Again, in words that name scheduled tasks too.
  func testAScheduledTurnCountsTowardTheOwnTurnHold() async throws {
    let fixture = try await RotationFixture.make()
    let coordinator = fixture.coordinator
    let predecessor = fixture.first
    let line = cronLine
    let record = cronRecord
    await fixture.control.setOnWrite {
      await coordinator.activity(line, of: predecessor)
      await coordinator.activity(record, of: predecessor)
    }
    await coordinator.observe(fixture.observation(fraction: 0.10, owner: .rotateNow))
    let first = await endWithTheClockStill(fixture)
    XCTAssertEqual(first?.wait, .notAtPrompt(RotationRollback.backgroundTaskTurn.description))

    await fixture.control.setOnWrite { await coordinator.activity(record, of: predecessor) }
    await coordinator.observe(fixture.observation(fraction: 0.10))
    let second = await endWithTheClockStill(fixture)

    XCTAssertEqual(second?.phase, .pending)
    XCTAssertEqual(second?.wait, .backgroundTasksKeepWorking)
    XCTAssertEqual(
      RotationWait.backgroundTasksKeepWorking.description,
      "Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.")
    await expectEqual(await fixture.control.writes.count, 2)
    await expectEqual(await fixture.coordinator.guards.isStoppedByUser, false)
  }

  // MARK: The wait

  /// ⟲ The wait is AgentSignalsCore's own wait for the same record: one number.
  func testTheRecordWaitIsTheSignalsOwn() {
    XCTAssertEqual(RotationCoordinator.ownTurnRecordWait, AgentPaneSignals.originWaitSeconds)
  }
}
