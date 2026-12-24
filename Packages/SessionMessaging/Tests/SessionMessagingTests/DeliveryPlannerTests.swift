import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// S2 #5: FIFO per recipient, one in flight, a generation stamped per attempt (a stale one refused and
/// stamped again, I3), delivered only on the recipient's own record holding the id (A11), holds.
final class DeliveryPlannerTests: XCTestCase {
  func testOldestWaitingMessageGoesFirst() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let first = try await send(ledger, from: team.alice, to: team.bob.name, body: "first", book: team.book)
    try await send(ledger, from: team.carol, to: team.bob.name, body: "second", book: team.book, at: t0.addingTimeInterval(1))

    let step = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0.addingTimeInterval(2))

    guard case .type(let attempt) = step else { return XCTFail("expected type, got \(step)") }
    XCTAssertEqual(attempt.messageID, first.id)
    XCTAssertEqual(attempt.body, "first")
    XCTAssertEqual(attempt.wireID, first.wireID)
    XCTAssertEqual(attempt.senderName, team.alice.name)
  }

  func testNothingNewWhileAMessageToTheRecipientIsInFlight() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let first = try await send(ledger, from: team.alice, to: team.bob.name, body: "first", book: team.book)
    try await send(ledger, from: team.carol, to: team.bob.name, body: "second", book: team.book)
    let loop = driver(ledger, injector, board)

    _ = try await loop.step(team.bob.agentID)
    let second = try await loop.step(team.bob.agentID)

    guard case .inFlight(let message) = second else { return XCTFail("expected inFlight, got \(second)") }
    XCTAssertEqual(message.id, first.id)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.body), ["first"])
  }

  func testAnAttemptIsStampedWithTheActiveGeneration() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)

    let step = DeliveryPlanner.next(for: ready(successor), in: await ledger.snapshot, now: t0)

    guard case .type(let attempt) = step else { return XCTFail("expected type, got \(step)") }
    XCTAssertEqual(attempt.recipient, successor.ref)
  }

  func testAStaleGenerationIsRefusedAndTheNextStepStampsTheNewOne() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)
    let board = StatusBoard()
    await board.queue([ready(team.bob), ready(successor)])
    await board.set(ready(successor))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)

    let first = try await loop.step(team.bob.agentID)

    guard case .restamp(let stale) = first else { return XCTFail("expected restamp, got \(first)") }
    XCTAssertEqual(stale.recipient, team.bob.ref)
    let typedNothing = await injector.attempts
    XCTAssertTrue(typedNothing.isEmpty, "a write went to a generation that is no longer active")
    let waiting = await state(ledger, message.id)
    XCTAssertEqual(waiting, .queued)

    _ = try await loop.step(team.bob.agentID)

    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.recipient), [successor.ref])
  }

  func testOnlyTheRecipientsOwnRecordOfThatGenerationDelivers() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    _ = try await driver(ledger, FakeInjector(), board, clock: TestClock(t0.addingTimeInterval(10))).step(team.bob.agentID)

    let background = RecordedPrompt(recipient: team.bob.ref, markers: [], origin: .other, recordedAt: t0.addingTimeInterval(11))
    try await ledger.record(background)
    let otherGeneration = AgentRef(agentID: team.bob.agentID, generation: gen(2))
    try await ledger.record(RecordedPrompt(recipient: otherGeneration, markers: [message.wireID.rawValue], origin: .other, recordedAt: t0.addingTimeInterval(11)))
    try await ledger.record(RecordedPrompt(recipient: team.carol.ref, markers: [message.wireID.rawValue], origin: .other, recordedAt: t0.addingTimeInterval(11)))
    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [message.wireID.rawValue], origin: .other, recordedAt: t0.addingTimeInterval(9)))
    let notYet = await state(ledger, message.id)
    XCTAssertEqual(notYet, .typing, "a turn start, another generation's or agent's record, or an earlier record delivered it")

    let delivered = try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(11)))

    XCTAssertEqual(delivered.map(\.id), [message.id])
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .delivered)
    XCTAssertEqual(after?.evidence, .promptRecord)
  }

  func testTheSamePromptSeenTwiceCountsOnce() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)

    try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1)))
    let again = try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(2)))

    XCTAssertEqual(again, [])
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1)
  }

  func testACodexPaneGetsNothingBeforeItsFirstTurn() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)

    let before = DeliveryPlanner.next(for: ready(team.carol, finishedFirstTurn: false), in: await ledger.snapshot, now: t0)
    let after = DeliveryPlanner.next(for: ready(team.carol, finishedFirstTurn: true), in: await ledger.snapshot, now: t0)

    guard case .wait(_, let hold) = before else { return XCTFail("expected wait, got \(before)") }
    XCTAssertEqual(hold, .waitingForFirstTurn)
    XCTAssertEqual(hold.description, "waiting for this session's first turn")
    guard case .type = after else { return XCTFail("expected type, got \(after)") }
  }

  func testAHeldPaneWaitsWithItsReason() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let snapshot = await ledger.snapshot
    let gone = RecipientStatus(
      agent: team.bob.agentID, activeGeneration: nil, provider: .claude, hasFinishedFirstTurn: true, readiness: .ready)

    for hold in [DeliveryHold.agentWorking, .userTyping, .rotationInProgress, .usageLimit, .contextFull] {
      let step = DeliveryPlanner.next(for: holding(team.bob, hold), in: snapshot, now: t0)
      guard case .wait(_, let reason) = step else { return XCTFail("expected wait, got \(step)") }
      XCTAssertEqual(reason, hold)
    }
    guard case .wait(_, .notRunning) = DeliveryPlanner.next(for: gone, in: snapshot, now: t0) else {
      return XCTFail("a recipient with no live pane got a write")
    }
  }

  func testDeliverNowTakesThePickedMessage() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await send(ledger, from: team.alice, to: team.bob.name, body: "first", book: team.book)
    let picked = try await send(ledger, from: team.carol, to: team.bob.name, body: "second", book: team.book)

    let step = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0, deliverNow: picked.id)

    guard case .type(let attempt) = step else { return XCTFail("expected type, got \(step)") }
    XCTAssertEqual(attempt.messageID, picked.id)
  }

  func testAnExpiredMessageIsNeverTyped() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let dayLater = t0.addingTimeInterval(MessageLimits.standard.expiry)

    let step = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: dayLater)
    let expired = try await ledger.expireDue(now: dayLater)

    XCTAssertEqual(step, .idle)
    XCTAssertEqual(expired, [message.id])
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state.label, "Expired")
  }
}
