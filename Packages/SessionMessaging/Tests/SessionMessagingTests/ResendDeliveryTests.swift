import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// Send Again has no side door (lane-msg1): the message it stores is typed only by the delivery loop, and meets
/// every rule any message meets there — each hold, the breaker, the loop guard, a Codex pane's first turn, a
/// pane that isn't running, and a rotation's floor.
final class ResendDeliveryTests: XCTestCase {
  /// ⟲ Typed by the driver like any message, under its own wire id, and confirmed by its own record. The original
  /// is never typed.
  func testTheResendIsTypedAndConfirmedLikeAnyMessage() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()

    let outcome = try await driver(ledger, injector, board).step(team.bob.agentID)
    guard case .typed(let attempt) = outcome else { return XCTFail("expected typed, got \(outcome)") }
    try await ledger.record(try await promptRecord(of: resent, in: ledger, by: team.bob, at: t0.addingTimeInterval(61)))
    let confirmed = try await ledger.acknowledge(resent.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(62))

    XCTAssertEqual(attempt.wireID, resent.wireID)
    XCTAssertEqual(attempt.body, original.body.text)
    XCTAssertEqual(attempt.senderName, original.message.senderName)
    XCTAssertEqual(confirmed.id, resent.id)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [resent.id], "the original was typed")
    let after = await state(ledger, original.id)
    XCTAssertEqual(after, .failed)
  }

  /// ⟲ Every hold of the pane's verdict holds a resend: it waits with that reason, and nothing is typed.
  func testEveryHoldHoldsAResend() async throws {
    let holds: [DeliveryHold] = [
      .agentWorking, .userTyping, .inputUnconfirmed, .usageLimit, .contextFull, .lastTurnFailed, .automationPaused,
      .leadScrolledUp, .other("a reads-only session"),
    ]
    for hold in holds {
      let team = Team()
      let ledger = try await memoryLedger(team)
      let original = try await failed(ledger, team)
      let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
      let board = StatusBoard()
      await board.set(holding(team.bob, hold))
      let injector = FakeInjector()

      let outcome = try await driver(ledger, injector, board).step(team.bob.agentID)

      XCTAssertEqual(outcome, .waiting(resent, hold), "\(hold)")
      let attempts = await injector.attempts
      XCTAssertEqual(attempts, [], "\(hold): typed")
    }
  }

  /// ⟲ A Codex pane gets nothing before its first finished turn, and a pane that isn't running gets nothing.
  func testAResendWaitsForACodexPanesFirstTurnAndForARunningPane() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)
    try await ledger.recipientGone(team.carol.agentID, reason: .recipientGone, now: t0.addingTimeInterval(5))
    let resent = try await ledger.resend(sent.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    let board = StatusBoard()
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)

    await board.set(ready(team.carol, finishedFirstTurn: false))
    let beforeFirstTurn = try await loop.step(team.carol.agentID)
    await board.set(
      RecipientStatus(
        agent: team.carol.agentID, activeGeneration: nil, provider: .codex, hasFinishedFirstTurn: true, readiness: .ready))
    let notRunning = try await loop.step(team.carol.agentID)

    XCTAssertEqual(beforeFirstTurn, .waiting(resent, .waitingForFirstTurn))
    XCTAssertEqual(notRunning, .waiting(resent, .notRunning))
    let attempts = await injector.attempts
    XCTAssertEqual(attempts, [])
  }

  /// ⟲ The loop guard holds a resend like any message until Keep Delivering, and the turn it starts counts.
  func testAResendWaitsBehindTheLoopGuardAndItsTurnCounts() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team, limits: limited(turns: 1))
    try await Chat(team: team, ledger: ledger).deliver(from: team.carol, to: team.bob)
    let original = try await failed(ledger, team)
    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let loop = driver(ledger, FakeInjector(), board)

    let held = try await loop.step(team.bob.agentID)
    try await ledger.keepDelivering(team.bob.agentID, now: t0.addingTimeInterval(61))
    let typed = try await loop.step(team.bob.agentID)
    try await ledger.record(try await promptRecord(of: resent, in: ledger, by: team.bob, at: t0.addingTimeInterval(62)))

    XCTAssertEqual(held, .waiting(resent, .messageTurnsInARow(1)))
    guard case .typed = typed else { return XCTFail("expected typed, got \(typed)") }
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1, "the resend's turn did not count")
  }

  /// ⟲ The hop is the original's: Send Again never starts a reply chain over, and its turn carries that hop.
  func testAResendKeepsTheOriginalsHop() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await Chat(team: team, ledger: ledger).deliver(from: team.bob, to: team.alice)
    let reply = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    XCTAssertEqual(reply.hop, 2)
    try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(5))

    let resent = try await ledger.resend(reply.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    let board = StatusBoard()
    await board.set(ready(team.bob))
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)
    try await ledger.record(try await promptRecord(of: resent, in: ledger, by: team.bob, at: t0.addingTimeInterval(61)))

    XCTAssertEqual(resent.hop, 2)
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.turnHop, 2)
  }

  /// ⟲ After a rotation the resend goes to the successor only: below the floor it waits, and the typing record
  /// is stamped with the successor's generation.
  func testAfterARotationTheResendGoesToTheSuccessorOnly() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)
    _ = try await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0.addingTimeInterval(10))
    let resent = try await ledger.resend(
      original.id, book: team.book(replacing: team.bob, with: successor), search: FakeSearch(), now: t0.addingTimeInterval(60))
    let board = StatusBoard()
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)

    await board.set(ready(team.bob))
    let held = try await loop.step(team.bob.agentID)
    await board.set(ready(successor))
    let typed = try await loop.step(team.bob.agentID)

    XCTAssertEqual(held, .waiting(resent, .rotationInProgress))
    guard case .typed(let attempt) = typed else { return XCTFail("expected typed, got \(typed)") }
    XCTAssertEqual(attempt.recipient, successor.ref)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.recipient), [successor.ref])
  }
}
