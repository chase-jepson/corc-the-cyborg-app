import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// R3 (I11, S2 #3): v0's receive adapter recorded "applied" before the live hop, so a hop that failed and
/// was retried got re-acknowledged and never reached the session. In v1 the outcome is recorded after
/// the hop. A hop that wrote nothing (`.notWritten`) leaves the message waiting and the next step types
/// it again. A hop that threw may have written part of it (review-s2 H1): not confirmed, never typed again
/// before a search.
final class FailingHopTests: XCTestCase {
  func testAHopThatWroteNothingLeavesTheMessageWaitingAndTheNextStepTypesItAgain() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let injector = FakeInjector([.success(.notWritten("the verdict changed under the lock"))])
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let loop = driver(ledger, injector, board)

    let first = try await loop.step(team.bob.agentID)

    guard case .notWritten = first else { return XCTFail("expected notWritten, got \(first)") }
    let afterFailure = await ledger.state(of: message.id)
    XCTAssertEqual(afterFailure?.state, .queued, "a hop that wrote nothing must leave the message waiting")
    XCTAssertNil(afterFailure?.deliveredAt, "a hop that wrote nothing must not count as delivered")
    XCTAssertNil(afterFailure?.acknowledgedAt, "a hop that wrote nothing must not count as acknowledged")

    _ = try await loop.step(team.bob.agentID)

    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [message.id, message.id], "the retry never reached the session")
    let afterRetry = await ledger.state(of: message.id)
    XCTAssertEqual(afterRetry?.state, .typing)
    XCTAssertEqual(afterRetry?.attempts, 2)
  }

  func testAHopThatThrewIsNotConfirmedAndNeverTypedAgainOnItsOwn() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let injector = FakeInjector([.failure(HopFailed())])
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let loop = driver(ledger, injector, board)

    let first = try await loop.step(team.bob.agentID)
    let second = try await loop.step(team.bob.agentID)

    guard case .interrupted = first else { return XCTFail("expected interrupted, got \(first)") }
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state, .uncertain, "a hop that threw went back to the queue")
    XCTAssertEqual(after?.uncertainReason, .interrupted)
    XCTAssertEqual(second, .idle)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.count, 1, "a hop that may have written was typed again on its own")

    let retry = try await ledger.retry(message.id, search: FakeSearch(), now: t0.addingTimeInterval(60))
    _ = try await loop.step(team.bob.agentID)

    guard case .requeued = retry else { return XCTFail("expected requeued, got \(retry)") }
    let afterRetry = await injector.attempts
    XCTAssertEqual(afterRetry.count, 2, "Retry after a search found nothing types it again")
  }

  func testDeliveredOnlyAfterTheRecipientRecordsThePrompt() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let board = StatusBoard()
    await board.set(ready(team.bob))

    let outcome = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)

    guard case .typed = outcome else { return XCTFail("expected typed, got \(outcome)") }
    let typed = await state(ledger, message.id)
    XCTAssertEqual(typed, .typing, "a submitted write is not a delivery until the recipient records it")
    try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1)))
    let recorded = await state(ledger, message.id)
    XCTAssertEqual(recorded, .delivered)
  }
}
