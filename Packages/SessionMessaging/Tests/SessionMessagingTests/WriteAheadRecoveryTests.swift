import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// Write-ahead and launch recovery (S2 #4, I11, Review Focus 3): the typing record is on disk before the
/// first byte; after a crash with "typing" and no outcome, the recipient's records are searched — found
/// is delivered, anything else is not confirmed — and nothing is typed again on its own.
final class WriteAheadRecoveryTests: XCTestCase {
  private var scratch: Scratch!

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    scratch.remove()
  }

  func testTypingRecordIsWrittenBeforeTheInjectorRuns() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let injector = FakeInjector()
    let seen = Seen()
    await injector.observe { attempt in await seen.add(await ledger.state(of: attempt.messageID)?.state) }
    let board = StatusBoard()
    await board.set(ready(team.bob))

    _ = try await driver(ledger, injector, board).step(team.bob.agentID)

    let states = await seen.states
    XCTAssertEqual(states, [.typing], "the injector ran before the typing record was written")
    let after = await state(ledger, message.id)
    XCTAssertEqual(after, .typing)
  }

  func testCrashAfterTypingRecordFoundBySearchIsDeliveredAndNotRetyped() async throws {
    let team = Team()
    let message = try await crashWhileTyping(team)

    let reopened = try await reopen(team)
    let report = try await reopened.recoverAfterRestart(
      search: FakeSearch(results: [message.wireID: .found(at: t0.addingTimeInterval(1))]), now: t0.addingTimeInterval(60))

    XCTAssertEqual(report.delivered.map(\.id), [message.id])
    let recovered = await reopened.state(of: message.id)
    XCTAssertEqual(recovered?.state, .delivered)
    XCTAssertEqual(recovered?.evidence, .search)
    try await assertNothingTyped(reopened, for: team.bob)
  }

  func testCrashAfterTypingRecordNotFoundIsUncertainAndNeverRetyped() async throws {
    let team = Team()
    let message = try await crashWhileTyping(team)

    let reopened = try await reopen(team)
    let report = try await reopened.recoverAfterRestart(search: FakeSearch(), now: t0.addingTimeInterval(60))

    XCTAssertEqual(report.uncertain.map(\.id), [message.id])
    let recovered = await reopened.state(of: message.id)
    XCTAssertEqual(recovered?.state, .uncertain)
    XCTAssertEqual(recovered?.uncertainReason, .restarted)
    XCTAssertEqual(recovered?.state.label, "Not confirmed")
    try await assertNothingTyped(reopened, for: team.bob)
  }

  func testCrashAfterTypingRecordWithOnlyThePrefaceRecordedIsBodyLost() async throws {
    let team = Team()
    let message = try await crashWhileTyping(team)

    let reopened = try await reopen(team)
    let report = try await reopened.recoverAfterRestart(
      search: FakeSearch(results: [message.wireID: .prefaceOnly(at: t0.addingTimeInterval(1))]),
      now: t0.addingTimeInterval(60))

    XCTAssertEqual(report.uncertain.map(\.id), [message.id])
    XCTAssertEqual(report.delivered, [])
    let recovered = await reopened.state(of: message.id)
    XCTAssertEqual(recovered?.uncertainReason, .bodyLost)
    try await assertNothingTyped(reopened, for: team.bob)
  }

  func testCrashAfterTypingRecordWithUnreadableRecordsIsUncertain() async throws {
    let team = Team()
    let message = try await crashWhileTyping(team)

    let reopened = try await reopen(team)
    _ = try await reopened.recoverAfterRestart(
      search: FakeSearch(results: [message.wireID: .unavailable("the transcript is gone")]), now: t0.addingTimeInterval(60))

    let state = await state(reopened, message.id)
    XCTAssertEqual(state, .uncertain)
    try await assertNothingTyped(reopened, for: team.bob)
  }

  func testRestartedLedgerKeepsEveryState() async throws {
    let team = Team()
    let first = try await fileLedger(team)
    let waiting = try await send(first, from: team.alice, to: team.bob.name, body: "one", book: team.book)
    let confirmed = try await send(first, from: team.bob, to: team.alice.name, body: "two", book: team.book)
    let board = StatusBoard()
    await board.set(ready(team.alice))
    _ = try await driver(first, FakeInjector(), board).step(team.alice.agentID)
    try await first.record(try await promptRecord(of: confirmed, in: first, by: team.alice, at: t0.addingTimeInterval(1)))
    _ = try await first.acknowledge(confirmed.wireID.display, by: team.alice.ref, now: t0.addingTimeInterval(2))
    let before = await first.snapshot
    await release(first)

    let reopened = try await reopen(team)

    let after = await reopened.snapshot
    XCTAssertEqual(after, before)
    XCTAssertEqual(after.message(waiting.id)?.state, .queued)
    XCTAssertEqual(after.message(confirmed.id)?.state, .acknowledged)
    XCTAssertEqual(after.turns(of: team.alice.agentID).streak, 1)
    XCTAssertEqual(after.turns(of: team.alice.agentID).turnHop, 1)
  }

  // MARK: Helpers

  /// A message whose typing record is written, then the process "dies": the injector never returns.
  private func crashWhileTyping(_ team: Team) async throws -> LedgerMessage {
    let ledger = try await fileLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let snapshot = await ledger.snapshot
    let attempt = try XCTUnwrap(planned(snapshot, for: team.bob))
    try await ledger.beginTyping(attempt, activeGeneration: team.bob.ref.generation, now: t0.addingTimeInterval(1))
    await release(ledger)
    return message
  }

  private func planned(_ state: MessageLedgerState, for agent: MessagingAgent) -> MessageAttempt? {
    guard case .type(let attempt) = DeliveryPlanner.next(for: ready(agent), in: state, now: t0) else { return nil }
    return attempt
  }

  private func assertNothingTyped(_ ledger: MessageLedger, for agent: MessagingAgent) async throws {
    let injector = FakeInjector()
    let board = StatusBoard()
    await board.set(ready(agent))
    let outcome = try await driver(ledger, injector, board, clock: TestClock(t0.addingTimeInterval(120))).step(agent.agentID)
    XCTAssertEqual(outcome, .idle)
    let attempts = await injector.attempts
    XCTAssertTrue(attempts.isEmpty, "a message was typed again after the restart")
  }

  private var layout: AgentDataLayout { get throws { try AgentDataLayout(dataFolder: scratch.url) } }

  private func fileLedger(_ team: Team) async throws -> MessageLedger {
    try await MessageLedger.open(layout: try layout, project: team.alice.project)
  }

  /// A new process: the old ledger's journal let go of its lock (as the kernel does for a dead process).
  private func reopen(_ team: Team) async throws -> MessageLedger {
    let ledger = try await fileLedger(team)
    let isReadOnly = await ledger.isReadOnly
    XCTAssertFalse(isReadOnly)
    return ledger
  }

  private func release(_ ledger: MessageLedger) async {
    await ledger.close()
  }
}

private actor Seen {
  private(set) var states: [MessageState?] = []

  func add(_ state: MessageState?) { states.append(state) }
}
