import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// Delivered needs the whole message (A11, review-s1): the recipient's own record must hold the preface's
/// wire id AND the attempt's body nonce. The preface alone means the body never arrived.
final class BodyNonceTests: XCTestCase {
  func testAPrefaceOnlyRecordIsNotADelivery() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await loop.step(team.bob.agentID)

    let delivered = try await ledger.record(
      try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1), bodyArrived: false))

    XCTAssertEqual(delivered, [])
    let lost = await ledger.state(of: message.id)
    XCTAssertEqual(lost?.state, .uncertain)
    XCTAssertEqual(lost?.uncertainReason, .bodyLost)
    XCTAssertEqual(lost?.reason, "the session got the note but not the message text")
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1, "the preface alone still started a message turn")
    XCTAssertEqual(turns.turnHop, 1)
    let idle = try await loop.step(team.bob.agentID)
    XCTAssertEqual(idle, .idle, "a message whose body was lost was typed again on its own")
  }

  func testTheWholeRecordArrivingLaterDeliversIt() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)
    try await ledger.record(
      try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1), bodyArrived: false))

    let delivered = try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(2)))

    XCTAssertEqual(delivered.map(\.id), [message.id])
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1, "one prompt counted as two message turns")
  }

  func testAWholeRecordWithAnotherAttemptsNonceDoesNotDeliver() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)
    let first = await ledger.state(of: message.id)
    let oldNonce = try XCTUnwrap(first?.lastAttempt?.bodyNonce)
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(6))
    _ = try await ledger.retry(message.id, search: FakeSearch(), now: t0.addingTimeInterval(10))
    _ = try await driver(ledger, FakeInjector(), board, clock: TestClock(t0.addingTimeInterval(11))).step(team.bob.agentID)

    let preface = simulatedPreface(wireID: message.wireID, sender: message.message.senderName)
    let oldWhole = preface + "\nCorc body \(oldNonce) starts\n\(message.body.text)\nCorc body \(oldNonce) ends"
    let delivered = try await ledger.record(
      RecordedPrompt(recipient: team.bob.ref, markers: hexRuns(oldWhole), origin: .other, recordedAt: t0.addingTimeInterval(12)))

    XCTAssertEqual(delivered, [], "the previous attempt's nonce delivered the new attempt")
    let after = await ledger.state(of: message.id)
    XCTAssertNotEqual(after?.state, .delivered)
  }

  func testALatePrefaceOnlyRecordIsABodyLossAndCountsTheTurn() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(5))

    try await ledger.record(
      try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(6), bodyArrived: false))
    let reply = try await send(ledger, from: team.bob, to: team.alice.name, book: team.book, at: t0.addingTimeInterval(7))

    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.uncertainReason, .bodyLost, "a preface recorded after the window was not seen as a lost body")
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1, "the late preface's turn was not counted")
    XCTAssertEqual(reply.hop, 2, "a reply in the late preface's turn started a new chain")
  }

  func testTheTypingRecordHoldsTheNonceTheInjectorTypes() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector([.success(.notWritten("held under the lock"))])
    let recorded = Recorded()
    await injector.observe { attempt in
      await recorded.add(attempt.bodyNonce, await ledger.state(of: attempt.messageID)?.lastAttempt?.bodyNonce)
    }
    try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let loop = driver(ledger, injector, board)

    _ = try await loop.step(team.bob.agentID)
    _ = try await loop.step(team.bob.agentID)

    let pairs = await recorded.pairs
    guard pairs.count == 2 else { return XCTFail("expected two typing attempts, got \(pairs.count)") }
    for pair in pairs {
      XCTAssertEqual(pair.typed, pair.inLedger, "the typing record holds another nonce than the one typed")
    }
    XCTAssertNotEqual(pairs[0].typed, pairs[1].typed, "a re-type reused the earlier attempt's nonce")
  }

  func testRetryOfALostBodyTypesItAgainWithANewNonce() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await loop.step(team.bob.agentID)
    try await ledger.record(
      try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1), bodyArrived: false))

    let outcome = try await ledger.retry(
      message.id, search: FakeSearch(results: [message.wireID: .prefaceOnly(at: t0.addingTimeInterval(1))]),
      now: t0.addingTimeInterval(60))
    _ = try await loop.step(team.bob.agentID)

    guard case .requeued = outcome else { return XCTFail("expected requeued, got \(outcome)") }
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [message.id, message.id])
    XCTAssertNotEqual(attempts[0].bodyNonce, attempts[1].bodyNonce)
  }

  func testNonceIsSixteenHexAndFreshEachTime() {
    let first = BodyNonce.fresh()
    let second = BodyNonce.fresh()

    XCTAssertEqual(first.rawValue.count, 16)
    XCTAssertEqual(BodyNonce(first.rawValue.uppercased()), first)
    XCTAssertNotEqual(first, second)
    XCTAssertNil(BodyNonce("0123456789abcde"))
    XCTAssertNil(BodyNonce("0123456789abcdeg"))
  }
}

private actor Recorded {
  private(set) var pairs: [(typed: BodyNonce, inLedger: BodyNonce?)] = []

  func add(_ typed: BodyNonce, _ inLedger: BodyNonce?) { pairs.append((typed, inLedger)) }
}
