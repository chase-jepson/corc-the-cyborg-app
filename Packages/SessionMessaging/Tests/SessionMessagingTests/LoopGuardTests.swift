import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// A13 / I21 (S2 #6): message loops end — a reply-chain hop cap, a cap on message-started turns in a row
/// with no owner prompt between, and no send to oneself. Plus who may send at all (I3).
final class LoopGuardTests: XCTestCase {
  func testASendToOneselfIsRefused() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)

    for address in [team.alice.name, team.alice.agentID.description] {
      do {
        try await send(ledger, from: team.alice, to: address, book: team.book)
        XCTFail("a send to oneself went through")
      } catch let refusal as SendRefusal {
        XCTAssertEqual(refusal, .toSelf)
      }
    }
    let messages = await ledger.snapshot.messages
    XCTAssertTrue(messages.isEmpty)
  }

  func testAReplyChainStopsPastSixHops() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    var speakers = (team.alice, team.bob)

    for hop in 1...MessageLimits.standard.maximumHop {
      let message = try await chat.deliver(from: speakers.0, to: speakers.1)
      XCTAssertEqual(message.hop, hop)
      speakers = (speakers.1, speakers.0)
    }

    do {
      try await send(ledger, from: speakers.0, to: speakers.1.name, book: team.book)
      XCTFail("hop 7 went through")
    } catch let refusal as SendRefusal {
      XCTAssertEqual(refusal, .chainTooLong(hop: 7, limit: 6))
      XCTAssertEqual(refusal.description, "Reply chain too long — ask your owner.")
    }
  }

  func testAnOwnerPromptStartsTheChainOver() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    let first = try await chat.deliver(from: team.alice, to: team.bob)
    let reply = try await send(ledger, from: team.bob, to: team.alice.name, book: team.book)
    XCTAssertEqual(reply.hop, first.hop + 1)

    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [], origin: .owner, recordedAt: t0.addingTimeInterval(100)))
    let afterOwner = try await send(ledger, from: team.bob, to: team.carol.name, book: team.book)

    XCTAssertEqual(afterOwner.hop, 1)
  }

  func testOnlyAProvenOwnerPromptStartsTheChainOver() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    try await chat.deliver(from: team.alice, to: team.bob)

    for origin in [PromptOrigin.other, .automation] {
      try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [], origin: origin, recordedAt: t0.addingTimeInterval(100)))
    }
    let kept = await ledger.snapshot.turns(of: team.bob.agentID)
    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [], origin: .owner, recordedAt: t0.addingTimeInterval(101)))
    let reset = await ledger.snapshot.turns(of: team.bob.agentID)

    XCTAssertEqual(kept.streak, 1, "a prompt of unknown origin or a rotation write reset the loop guard")
    XCTAssertEqual(kept.turnHop, 1)
    XCTAssertTrue(reset.isOwnerTurn)
  }

  func testAnOwnerPromptOlderThanTheLastMessageTurnResetsNothing() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    try await chat.deliver(from: team.alice, to: team.bob)

    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [], origin: .owner, recordedAt: t0.addingTimeInterval(0.5)))
    let afterOld = await ledger.snapshot.turns(of: team.bob.agentID)
    let reply = try await send(ledger, from: team.bob, to: team.alice.name, book: team.book, at: t0.addingTimeInterval(3))

    XCTAssertEqual(afterOld.streak, 1, "an owner prompt from before the message turn reset the loop guard")
    XCTAssertEqual(reply.hop, 2)
  }

  func testDeliveriesHoldAfterTenMessageTurnsInARow() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    for _ in 0..<MessageLimits.standard.messageTurnsInARow {
      try await chat.deliver(from: team.alice, to: team.bob, owner: true)
    }
    try await send(ledger, from: team.alice, to: team.bob.name, body: "one more", book: team.book)

    let held = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0)
    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: ["0123456789abcdef"], origin: .automation, recordedAt: t0.addingTimeInterval(500)))
    let stillHeld = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0)
    try await ledger.record(RecordedPrompt(recipient: team.bob.ref, markers: [], origin: .owner, recordedAt: t0.addingTimeInterval(501)))
    let released = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0)

    guard case .wait(_, let hold) = held else { return XCTFail("expected a hold, got \(held)") }
    XCTAssertEqual(hold, .messageTurnsInARow(10))
    XCTAssertEqual(hold.description, "10 message turns in a row")
    guard case .wait(_, .messageTurnsInARow) = stillHeld else { return XCTFail("a rotation prompt released the hold") }
    guard case .type = released else { return XCTFail("the owner's prompt did not release the hold: \(released)") }
  }

  func testKeepDeliveringStartsTheTurnCountOverButNotTheChain() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let chat = Chat(team: team, ledger: ledger)
    for _ in 0..<MessageLimits.standard.messageTurnsInARow {
      try await chat.deliver(from: team.alice, to: team.bob, owner: true)
    }

    try await ledger.keepDelivering(team.bob.agentID, now: t0.addingTimeInterval(600))

    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 0)
    XCTAssertEqual(turns.turnHop, 1, "Keep Delivering started the reply chain over")
  }

  func testOnlyTheActiveGenerationOfAnAgentOfThisProjectSends() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let successor = makeAgent(team.alice.name, id: team.alice.agentID, generation: 2)
    let book = team.book(replacing: team.alice, with: successor)
    let stranger = makeAgent("claude·personal·opus 9")

    await XCTAssertRefusal(.staleSender(sent: gen(1), active: gen(2))) {
      try await send(ledger, from: team.alice, to: team.bob.name, book: book)
    }
    await XCTAssertRefusal(.unknownSender) {
      try await send(ledger, from: stranger, to: team.bob.name, book: book)
    }
    await XCTAssertRefusal(.address(.unknown("nobody"))) {
      try await send(ledger, from: successor, to: "nobody", book: book)
    }
    let sent = try await send(ledger, from: successor, to: team.bob.name, book: book)
    XCTAssertEqual(sent.sender, successor.ref)
  }
}

/// Sends and delivers one message at a time: typed by the driver, recorded by the recipient.
struct Chat {
  let team: Team
  let ledger: MessageLedger

  /// `owner: true` puts an owner prompt in the sender first, so its sends start a new chain (hop 1).
  @discardableResult
  func deliver(from sender: MessagingAgent, to recipient: MessagingAgent, owner: Bool = false) async throws -> LedgerMessage {
    if owner {
      try await ledger.record(RecordedPrompt(recipient: sender.ref, markers: [], origin: .owner, recordedAt: t0))
    }
    let message = try await send(ledger, from: sender, to: recipient.name, book: team.book)
    let board = StatusBoard()
    await board.set(ready(recipient))
    _ = try await driver(ledger, FakeInjector(), board).step(recipient.agentID)
    try await ledger.record(try await promptRecord(of: message, in: ledger, by: recipient, at: t0.addingTimeInterval(1)))
    _ = try await ledger.acknowledge(message.wireID.rawValue, by: recipient.ref, now: t0.addingTimeInterval(2))
    return message
  }
}

func XCTAssertRefusal(
  _ expected: SendRefusal, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void
) async {
  do {
    try await body()
    XCTFail("expected \(expected)", file: file, line: line)
  } catch let refusal as SendRefusal {
    XCTAssertEqual(refusal, expected, file: file, line: line)
  } catch {
    XCTFail("unexpected \(error)", file: file, line: line)
  }
}
