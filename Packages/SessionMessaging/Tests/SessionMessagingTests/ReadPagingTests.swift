import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// `read_messages` pages (review-s5): ~120 unconfirmed 16 KB bodies would pass the bridge's 2 MB response
/// line, so it reads a page at a time with a cursor. And a send's request id from the bridge maps onto the
/// ledger's request dedupe.
final class ReadPagingTests: XCTestCase {
  func testPagesWalkEveryUnconfirmedMessageOnceInOrder() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await deliverMany(45, to: team.bob, in: ledger, team: team)

    var seen: [UUID] = []
    var cursor: MessageCursor?
    var pages: [Int] = []
    repeat {
      let page = try await ledger.unconfirmed(for: team.bob.agentID, after: cursor)
      pages.append(page.messages.count)
      seen += page.messages.map(\.id)
      cursor = page.next
    } while cursor != nil && pages.count < 10

    XCTAssertEqual(pages, [20, 20, 5])
    XCTAssertEqual(seen, sent.map(\.id))
  }

  func testAPageHoldsAtLeastOneAndAtMostFifty() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await deliverMany(55, to: team.bob, in: ledger, team: team)

    let huge = try await ledger.unconfirmed(for: team.bob.agentID, limit: 500)
    let none = try await ledger.unconfirmed(for: team.bob.agentID, limit: 0)

    XCTAssertEqual(huge.messages.count, 50)
    XCTAssertNotNil(huge.next)
    XCTAssertEqual(none.messages.count, 1)
  }

  func testAFullPageOfLargestBodiesFitsTheBridgeResponseLine() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let worst = String(repeating: "\"", count: MessageLimits.standard.maximumBodyBytes)
    try await deliverMany(50, to: team.bob, in: ledger, team: team, body: worst)

    let page = try await ledger.unconfirmed(for: team.bob.agentID, limit: .max)
    let encoded = try JSONEncoder().encode(page.messages.map(\.body.text))

    XCTAssertEqual(page.messages.count, 50)
    XCTAssertLessThan(encoded.count, 2 * 1024 * 1024 - 64 * 1024, "a full page leaves no room under the 2 MB line")
  }

  func testAcknowledgedMessagesDropOutAndTheCursorStillContinues() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await deliverMany(4, to: team.bob, in: ledger, team: team)

    let first = try await ledger.unconfirmed(for: team.bob.agentID, limit: 2)
    _ = try await ledger.acknowledge(sent[1].wireID.rawValue, by: team.bob.ref, now: t0.addingTimeInterval(500))
    _ = try await ledger.acknowledge(sent[2].wireID.rawValue, by: team.bob.ref, now: t0.addingTimeInterval(500))
    let second = try await ledger.unconfirmed(for: team.bob.agentID, after: first.next, limit: 2)

    XCTAssertEqual(first.messages.map(\.id), [sent[0].id, sent[1].id])
    XCTAssertEqual(second.messages.map(\.id), [sent[3].id])
    XCTAssertNil(second.next)
  }

  func testACursorThatIsNotOneOfTheAgentsIsRefusedNotAnEmptyPage() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await deliverMany(3, to: team.bob, in: ledger, team: team)
    let toAlice = try await send(ledger, from: team.bob, to: team.alice.name, book: team.book)
    let alicesCursor = "c-" + toAlice.id.uuidString.lowercased()

    for text in [alicesCursor, "c-" + UUID().uuidString, sent[0].id.uuidString, sent[0].wireID.display, "c-", "next"] {
      do {
        _ = try await ledger.readMessages(for: team.bob.ref, after: text, now: t0.addingTimeInterval(500))
        XCTFail("the cursor \(text) was taken")
      } catch let refusal as ReadRefusal {
        XCTAssertEqual(refusal, .unknownCursor)
        XCTAssertEqual(refusal.description, "That cursor isn't one of your messages — call read_messages without `after`.")
      }
    }
    do {
      _ = try await ledger.unconfirmed(for: team.bob.agentID, after: try XCTUnwrap(MessageCursor(alicesCursor)))
      XCTFail("the Messages list's read took another agent's cursor")
    } catch let refusal as ReadRefusal {
      XCTAssertEqual(refusal, .unknownCursor)
    }
  }

  func testACursorIsNeverABareMessageID() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    try await deliverMany(3, to: team.bob, in: ledger, team: team)

    let page = try await ledger.readMessages(for: team.bob.ref, limit: 1, now: t0.addingTimeInterval(500))
    let next = try XCTUnwrap(page.next)

    XCTAssertTrue(next.description.hasPrefix("c-"))
    XCTAssertNil(MessageCursor(page.messages[0].id.uuidString))
    let second = try await ledger.readMessages(for: team.bob.ref, after: next.description, limit: 1, now: t0.addingTimeInterval(501))
    XCTAssertEqual(second.messages.count, 1)
    XCTAssertNotEqual(second.messages.first?.id, page.messages.first?.id)
  }

  /// ⟲ (review-f2 N2) The bridge's read takes the NEWEST page, in queue order, in one step. Only a reader
  /// that may change state turns a not-confirmed message on it delivered.
  func testReadNewestTakesTheNewestPageInQueueOrder() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await deliverMany(23, to: team.bob, in: ledger, team: team, bodyLostAt: [21])

    let looked = try await ledger.readNewest(for: team.bob.ref, changingState: false, now: t0.addingTimeInterval(500))
    let stillLost = await ledger.state(of: sent[21].id)?.state
    let read = try await ledger.readNewest(for: team.bob.ref, changingState: true, now: t0.addingTimeInterval(501))
    let two = try await ledger.readNewest(for: team.bob.ref, limit: 2, changingState: false, now: t0.addingTimeInterval(502))

    XCTAssertEqual(looked.map(\.id), sent[3...].map(\.id))
    XCTAssertEqual(stillLost, .uncertain)
    XCTAssertEqual(read.map(\.id), sent[3...].map(\.id))
    XCTAssertEqual(read[18].state, .delivered)
    XCTAssertEqual(two.map(\.id), sent[21...].map(\.id))
  }

  func testABridgeRequestIDMustBeAUUIDAndDedupesTheSend() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let id = UUID()

    XCTAssertNil(SendRequest(clientRequestID: "7", sender: team.alice.ref, to: team.bob.name, body: "hi"))
    XCTAssertNil(SendRequest(clientRequestID: "", sender: team.alice.ref, to: team.bob.name, body: "hi"))
    let first = try XCTUnwrap(
      SendRequest(clientRequestID: id.uuidString.lowercased(), sender: team.alice.ref, to: team.bob.name, body: "hi"))
    let resent = try XCTUnwrap(
      SendRequest(clientRequestID: id.uuidString, sender: team.alice.ref, to: team.bob.name, body: "hi"))
    let stored = try await ledger.send(first, book: team.book, now: t0)
    let again = try await ledger.send(resent, book: team.book, now: t0.addingTimeInterval(1))

    XCTAssertEqual(again.id, stored.id)
    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages.count, 1)
  }

  /// `count` messages to `recipient`, each typed and recorded whole, from Alice and Carol in turn, with an
  /// owner prompt after each (the waiting, hourly and turns-in-a-row limits stay clear).
  @discardableResult
  private func deliverMany(
    _ count: Int, to recipient: MessagingAgent, in ledger: MessageLedger, team: Team, body: String = "Please review.",
    bodyLostAt lost: Set<Int> = []
  ) async throws -> [LedgerMessage] {
    let board = StatusBoard()
    await board.set(ready(recipient))
    let loop = driver(ledger, FakeInjector(), board)
    var sent: [LedgerMessage] = []
    for index in 0..<count {
      let sender = index.isMultiple(of: 2) ? team.alice : team.carol
      let message = try await send(ledger, from: sender, to: recipient.name, body: body, book: team.book)
      _ = try await loop.step(recipient.agentID)
      try await ledger.record(
        try await promptRecord(
          of: message, in: ledger, by: recipient, at: t0.addingTimeInterval(1), bodyArrived: !lost.contains(index)))
      try await ledger.record(RecordedPrompt(recipient: recipient.ref, markers: [], origin: .owner, recordedAt: t0.addingTimeInterval(2)))
      sent.append(message)
    }
    return sent
  }
}

