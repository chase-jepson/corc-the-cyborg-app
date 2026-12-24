import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// I2 (S2 #5): at a won cutover, waiting messages go to the successor; delivered-but-unconfirmed ones are
/// listed in the kickoff and readable with `read_messages`, never typed again; a rollback leaves the
/// waiting ones on the predecessor.
final class CutoverTests: XCTestCase {
  func testCutoverSendsWaitingMessagesToTheSuccessorAndListsUnconfirmedOnes() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)
    let got = try await send(ledger, from: team.alice, to: team.bob.name, body: "Already typed.\nSecond line.", book: team.book)
    _ = try await loop.step(team.bob.agentID)
    try await ledger.record(try await promptRecord(of: got, in: ledger, by: team.bob, at: t0.addingTimeInterval(1)))
    let waiting = try await send(ledger, from: team.carol, to: team.bob.name, body: "Still waiting.", book: team.book)
    await board.set(holding(team.bob, .rotationInProgress))
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)

    let cutover = try await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0.addingTimeInterval(5))

    XCTAssertEqual(cutover.unconfirmed.map(\.id), [got.id])
    XCTAssertEqual(cutover.kickoffLines, ["\(got.wireID.display) from \(team.alice.name): Already typed."])
    XCTAssertEqual(cutover.waiting.map(\.id), [waiting.id])
    let readable = try await ledger.unconfirmed(for: team.bob.agentID)
    XCTAssertEqual(readable.messages.map(\.id), [got.id])

    await board.set(ready(successor))
    _ = try await loop.step(team.bob.agentID)
    try await ledger.record(try await promptRecord(of: waiting, in: ledger, by: successor, at: t0.addingTimeInterval(7)))
    let idle = try await loop.step(team.bob.agentID)

    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [got.id, waiting.id], "an unconfirmed message was typed again")
    XCTAssertEqual(attempts.last?.recipient, successor.ref)
    XCTAssertEqual(idle, .idle)
  }

  func testAMessageBeingTypedAtCutoverIsNotConfirmedAndNotRetyped() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await driver(ledger, injector, board).step(team.bob.agentID)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)

    let cutover = try await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0.addingTimeInterval(5))

    XCTAssertEqual(cutover.interrupted.map(\.id), [message.id])
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.uncertainReason, .rotated)
    await board.set(ready(successor))
    let step = try await driver(ledger, injector, board).step(team.bob.agentID)
    XCTAssertEqual(step, .idle)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.count, 1)
  }

  func testACutoverBeforeAnUnwrittenHopSendsTheMessageToTheSuccessor() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)
    let injector = FakeInjector([.success(.notWritten("the pane changed under the lock"))])
    await injector.observe { _ in _ = try? await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0) }
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    _ = try await driver(ledger, injector, board).step(team.bob.agentID)
    let afterHop = await state(ledger, message.id)
    await board.set(ready(successor))
    let retyped = FakeInjector()
    _ = try await driver(ledger, retyped, board).step(team.bob.agentID)

    XCTAssertEqual(afterHop, .queued, "a message never typed was stranded as not confirmed")
    let attempts = await retyped.attempts
    XCTAssertEqual(attempts.map(\.recipient), [successor.ref])
  }

  func testARollbackLeavesWaitingMessagesOnThePredecessor() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(holding(team.bob, .rotationInProgress))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let held = try await loop.step(team.bob.agentID)
    await board.set(ready(team.bob))
    _ = try await loop.step(team.bob.agentID)

    guard case .waiting(_, .rotationInProgress) = held else { return XCTFail("expected a rotation hold, got \(held)") }
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [message.id])
    XCTAssertEqual(attempts.map(\.recipient), [team.bob.ref])
  }
}
