import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// §5 limits (S2 #6, PF15): 30 sends per agent per hour, 10 waiting per recipient, 24 h expiry, 16 KB
/// bodies; and a retried send is one message.
final class SendLimitsTests: XCTestCase {
  func testThirtySendsPerAgentPerHour() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    for index in 0..<30 {
      let recipient = index.isMultiple(of: 2) ? team.bob : team.carol
      let sent = try await send(ledger, from: team.alice, to: recipient.name, book: team.book, at: t0.addingTimeInterval(Double(index)))
      try await ledger.cancel(sent.id, now: t0.addingTimeInterval(Double(index)))
    }

    await XCTAssertRefusal(.tooManySends(limit: 30)) {
      try await send(ledger, from: team.alice, to: team.bob.name, book: team.book, at: t0.addingTimeInterval(3_599))
    }
    let anHourLater = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book, at: t0.addingTimeInterval(3_600))
    XCTAssertEqual(anHourLater.state, .queued)
  }

  func testTenWaitingPerRecipient() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    for _ in 0..<10 {
      try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    }

    await XCTAssertRefusal(.recipientFull(name: team.bob.name, limit: 10)) {
      try await send(ledger, from: team.carol, to: team.bob.name, book: team.book)
    }
    let toAnother = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)
    XCTAssertEqual(toAnother.state, .queued)
  }

  func testAWaitingMessageExpiresAfterADay() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let message = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let early = try await ledger.expireDue(now: t0.addingTimeInterval(86_399))
    let due = try await ledger.expireDue(now: t0.addingTimeInterval(86_400))

    XCTAssertEqual(early, [])
    XCTAssertEqual(due, [message.id])
    let after = await state(ledger, message.id)
    XCTAssertEqual(after, .expired)
  }

  func testABodyOverSixteenKilobytesIsRefused() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)

    await XCTAssertRefusal(.body(.tooLong(bytes: 16_385, limit: 16_384))) {
      try await send(ledger, from: team.alice, to: team.bob.name, body: String(repeating: "x", count: 16_385), book: team.book)
    }
    await XCTAssertRefusal(.body(.empty)) {
      try await send(ledger, from: team.alice, to: team.bob.name, body: "\u{1B}\n ", book: team.book)
    }
  }

  func testTheSameRequestSentTwiceIsOneMessage() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let request = UUID()

    let first = try await send(ledger, from: team.alice, to: team.bob.name, body: "once", book: team.book, request: request)
    let again = try await send(ledger, from: team.alice, to: team.bob.name, body: "once", book: team.book, request: request)

    XCTAssertEqual(again.id, first.id)
    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages.count, 1)
  }

  func testARequestIDReusedForAnotherMessageIsRefused() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let request = UUID()
    let first = try await send(ledger, from: team.alice, to: team.bob.name, body: "deploy\r\nstaging", book: team.book, request: request)

    await XCTAssertRefusal(.requestReused) {
      try await send(ledger, from: team.alice, to: team.carol.name, body: "revert main", book: team.book, request: request)
    }
    await XCTAssertRefusal(.requestReused) {
      try await send(ledger, from: team.alice, to: team.bob.name, body: "revert main", book: team.book, request: request)
    }
    await XCTAssertRefusal(.requestReused) {
      try await send(ledger, from: team.alice, to: team.carol.name, body: "deploy\r\nstaging", book: team.book, request: request)
    }
    let resend = try await send(
      ledger, from: team.alice, to: team.bob.agentID.description, body: "deploy\nstaging", book: team.book, request: request)

    XCTAssertEqual(resend.id, first.id, "a resend naming the same recipient and the same cleaned text is the same message")
    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages.map(\.id), [first.id])
    XCTAssertEqual(SendRefusal.requestReused.description, "This request id was already used for another message.")
  }

  func testTheRequestKeyIncludesTheSender() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let shared = UUID()

    let fromAlice = try await send(ledger, from: team.alice, to: team.bob.name, body: "same words", book: team.book, request: shared)
    let fromCarol = try await send(ledger, from: team.carol, to: team.bob.name, body: "same words", book: team.book, request: shared)

    XCTAssertNotEqual(fromAlice.id, fromCarol.id, "another sender's equal request id swallowed its message")
    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages.count, 2)
  }

  func testAStoredMessageNamesItsSenderAndRecipient() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)

    let message = try await send(ledger, from: team.alice, to: team.bob.agentID.description, book: team.book)

    XCTAssertEqual(message.message.senderName, team.alice.name)
    XCTAssertEqual(message.message.recipientName, team.bob.name)
    XCTAssertEqual(message.recipient, team.bob.agentID)
    XCTAssertEqual(message.message.expiresAt, t0.addingTimeInterval(86_400))
    XCTAssertEqual(message.state.label, "Waiting")
  }
}
