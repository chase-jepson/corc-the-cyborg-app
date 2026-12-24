import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// `ack_message`, `message_status`, `read_messages`, Retry and Cancel (§3.9, §5, A11).
final class AcknowledgeRetryTests: XCTestCase {
  func testTheRecipientAcknowledgesByWireIDInEitherCase() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: true)

    let confirmed = try await ledger.acknowledge(message.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(3))
    let again = try await ledger.acknowledge(message.wireID.rawValue, by: team.bob.ref, now: t0.addingTimeInterval(4))

    XCTAssertEqual(confirmed.state, .acknowledged)
    XCTAssertEqual(confirmed.state.label, "Confirmed")
    XCTAssertEqual(again, confirmed)
    let readable = try await ledger.unconfirmed(for: team.bob.agentID)
    XCTAssertEqual(readable.messages, [])
  }

  func testAMessageWhoseBodyWasLostCanBeAcknowledgedOnlyAfterReadMessages() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: false)
    try await ledger.record(
      try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1), bodyArrived: false))

    do {
      _ = try await ledger.acknowledge(message.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(2))
      XCTFail("a message whose text never arrived was confirmed")
    } catch let refusal as AcknowledgementRefusal {
      XCTAssertEqual(refusal, .bodyNotArrived)
      XCTAssertEqual(refusal.description, "The message text didn't arrive — call read_messages to get it, then ack.")
    }
    let page = try await ledger.readMessages(for: team.bob.ref, now: t0.addingTimeInterval(3))
    let confirmed = try await ledger.acknowledge(message.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(4))

    XCTAssertEqual(page.messages.map(\.id), [message.id])
    XCTAssertEqual(page.messages.first?.body.text, message.body.text)
    XCTAssertEqual(page.messages.first?.evidence, .readMessages)
    XCTAssertEqual(confirmed.state, .acknowledged)
  }

  func testOnlyTheRecipientsReadMessagesFetchesTheText() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: false)
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(6))

    let carolsPage = try await ledger.readMessages(for: team.carol.ref, now: t0.addingTimeInterval(7))
    let listed = try await ledger.unconfirmed(for: team.bob.agentID)

    XCTAssertEqual(carolsPage.messages, [])
    XCTAssertEqual(listed.messages.first?.state, .uncertain, "the Messages list's read changed a message")
  }

  func testAckTakesTheFirstWireIDInWhatTheAgentSent() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: true)

    let confirmed = try await ledger.acknowledge("ack_message \(message.wireID.display).", by: team.bob.ref, now: t0.addingTimeInterval(3))
    let status = try await ledger.status(of: "\"\(message.wireID.display)\"", askedBy: team.alice.ref)

    XCTAssertEqual(confirmed.id, message.id)
    XCTAssertEqual(status.id, message.id)
  }

  func testAnotherAgentCannotAcknowledgeIt() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: true)

    do {
      _ = try await ledger.acknowledge(message.wireID.display, by: team.carol.ref, now: t0.addingTimeInterval(3))
      XCTFail("another agent acknowledged it")
    } catch let refusal as AcknowledgementRefusal {
      XCTAssertEqual(refusal, .notFound(message.wireID.display))
    }
    let after = await state(ledger, message.id)
    XCTAssertEqual(after, .delivered)
  }

  func testAnAcknowledgementBeforeTheRecordIsADelivery() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: false)

    let confirmed = try await ledger.acknowledge(message.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(3))

    XCTAssertEqual(confirmed.state, .acknowledged)
    XCTAssertNotNil(confirmed.deliveredAt)
    let turns = await ledger.snapshot.turns(of: team.bob.agentID)
    XCTAssertEqual(turns.streak, 1)
  }

  func testStatusIsForTheSenderAndTheRecipientOnly() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let forSender = try await ledger.status(of: message.wireID.display, askedBy: team.alice.ref)
    let forRecipient = try await ledger.status(of: message.wireID.display, askedBy: team.bob.ref)

    XCTAssertEqual(forSender.id, message.id)
    XCTAssertEqual(forRecipient.id, message.id)
    do {
      _ = try await ledger.status(of: message.wireID.display, askedBy: team.carol.ref)
      XCTFail("another agent read the status")
    } catch let refusal as StatusRefusal {
      XCTAssertEqual(refusal, .noMessage(message.wireID.display))
    }
  }

  func testStatusByRequestIDIsTheSendersOwnOnly() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let request = UUID()
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book, request: request)

    let byRequest = try await ledger.status(of: " \"\(request.uuidString.lowercased())\" ", askedBy: team.alice.ref)
    let byField = try await ledger.status(ofRequest: request, askedBy: team.alice.ref)
    let byWire = try await ledger.status(of: message.wireID.display, askedBy: team.alice.ref)

    XCTAssertEqual(byRequest, byWire)
    XCTAssertEqual(byField, byWire)
    for asker in [team.bob, team.carol] {
      do {
        _ = try await ledger.status(of: request.uuidString, askedBy: asker.ref)
        XCTFail("\(asker.name) found another agent's send by its request id")
      } catch let refusal as StatusRefusal {
        XCTAssertEqual(refusal, .noRequest)
        XCTAssertEqual(refusal.description, "No message with that request id was stored.")
      }
      do {
        _ = try await ledger.status(ofRequest: request, askedBy: asker.ref)
        XCTFail("\(asker.name) found another agent's send by its send_request_id")
      } catch let refusal as StatusRefusal {
        XCTAssertEqual(refusal, .noRequest)
      }
    }
    do {
      _ = try await ledger.status(of: UUID().uuidString, askedBy: team.alice.ref)
      XCTFail("an unknown request id was found")
    } catch let refusal as StatusRefusal {
      XCTAssertEqual(refusal, .noRequest)
    }
  }

  func testUnconfirmedAfterTheWindowAndRetryFindsItDelivered() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: false)
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(6))
    let readable = try await ledger.unconfirmed(for: team.bob.agentID)
    XCTAssertEqual(readable.messages.map(\.id), [message.id])

    let outcome = try await ledger.retry(
      message.id, search: FakeSearch(results: [message.wireID: .found(at: t0.addingTimeInterval(2))]),
      now: t0.addingTimeInterval(60))

    guard case .delivered(let delivered) = outcome else { return XCTFail("expected delivered, got \(outcome)") }
    XCTAssertEqual(delivered.evidence, .search)
  }

  func testRetryThatFindsNothingTypesItAgainOnce() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let injector = FakeInjector([.success(.enterWithheld("no paste echo", code: "screenBodyMissing"))])
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let loop = driver(ledger, injector, board)
    _ = try await loop.step(team.bob.agentID)
    let withheld = await ledger.state(of: message.id)
    XCTAssertEqual(withheld?.state, .uncertain)
    XCTAssertEqual(withheld?.uncertainReason, .enterWithheld)
    let idle = try await loop.step(team.bob.agentID)
    XCTAssertEqual(idle, .idle, "a not-confirmed message was typed again on its own")

    let outcome = try await ledger.retry(message.id, search: FakeSearch(), now: t0.addingTimeInterval(60))
    _ = try await loop.step(team.bob.agentID)

    guard case .requeued = outcome else { return XCTFail("expected requeued, got \(outcome)") }
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [message.id, message.id])
  }

  func testRetryWithRecordsThatCantBeSearchedChangesNothing() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await typed(ledger, team, recorded: false)
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(6))
    let search = FakeSearch(results: [message.wireID: .unavailable("the transcript is gone")])

    let unchecked = try await ledger.retry(message.id, search: search, now: t0.addingTimeInterval(60))
    let stillUncertain = await state(ledger, message.id)
    let anyway = try await ledger.retry(message.id, search: search, now: t0.addingTimeInterval(61), evenIfUnchecked: true)

    XCTAssertEqual(unchecked, .notChecked("the transcript is gone"))
    XCTAssertEqual(stillUncertain, .uncertain)
    guard case .requeued = anyway else { return XCTFail("expected requeued, got \(anyway)") }
  }

  func testCancelDropsAWaitingMessageButNotOneBeingTyped() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let inFlight = try await typed(ledger, team, recorded: false)
    let waiting = try await send(ledger, from: team.carol, to: team.bob.name, book: team.book)

    try await ledger.cancel(waiting.id, now: t0.addingTimeInterval(5))

    do {
      try await ledger.cancel(inFlight.id, now: t0.addingTimeInterval(5))
      XCTFail("a message being typed was cancelled")
    } catch let refusal as DeliveryRefusal {
      XCTAssertEqual(refusal, .wrongState(.typing))
    }
    let cancelled = await state(ledger, waiting.id)
    XCTAssertEqual(cancelled, .cancelled)
  }

  func testAGoneRecipientFailsItsWaitingMessages() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let failed = try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(5))

    XCTAssertEqual(failed, [message.id])
    let after = await ledger.state(of: message.id)
    XCTAssertEqual(after?.state.label, "Failed")
    XCTAssertEqual(after?.reason, "the recipient is gone")
  }

  /// Alice → Bob, typed by the driver at t0; with `recorded`, Bob's record at t0 + 1.
  private func typed(_ ledger: MessageLedger, _ team: Team, recorded: Bool) async throws -> LedgerMessage {
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    _ = try await driver(ledger, FakeInjector(), board).step(team.bob.agentID)
    if recorded {
      try await ledger.record(try await promptRecord(of: message, in: ledger, by: team.bob, at: t0.addingTimeInterval(1)))
    }
    return message
  }
}
