import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// Send Again (Chase's ruling Q-C, 2026-10-27; lane-msg1): a failed or expired message is stored again as a NEW
/// waiting message to the same recipient, linked to the original, which stays as it closed. Once per original,
/// through one check that both the write and Corc's ask use.
final class ResendTests: XCTestCase {
  /// ⟲ A new message: its own id, wire id and request id, a fresh expiry, the original's text, sender and hop, and
  /// the link both ways. The original keeps its state and reason.
  func testSendAgainStoresANewWaitingMessageLinkedToTheFailedOne() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let at = t0.addingTimeInterval(60)

    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: at)

    XCTAssertEqual(resent.state, .queued)
    XCTAssertNotEqual(resent.id, original.id)
    XCTAssertNotEqual(resent.wireID, original.wireID, "the original's wire id was reused")
    XCTAssertNotEqual(resent.message.requestID, original.message.requestID, "the original's request id was reused")
    XCTAssertEqual(resent.message.resentFrom, original.id)
    XCTAssertEqual(resent.sender, original.sender)
    XCTAssertEqual(resent.message.senderName, original.message.senderName)
    XCTAssertEqual(resent.recipient, original.recipient)
    XCTAssertEqual(resent.body, original.body)
    XCTAssertEqual(resent.hop, original.hop)
    XCTAssertEqual(resent.createdAt, at)
    XCTAssertEqual(resent.message.expiresAt, at.addingTimeInterval(MessageLimits.standard.expiry))
    XCTAssertNil(resent.resentAs)
    let after = await ledger.state(of: original.id)
    XCTAssertEqual(after?.state, .failed, "the original stays as it closed")
    XCTAssertEqual(after?.reason, "the recipient is gone")
    XCTAssertEqual(after?.resentAs, resent.id)
  }

  /// The new message carries the recipient's name now: a failover renames a pane, never its agent.
  func testTheResendNamesTheRecipientAsItIsCalledNow() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let renamed = makeAgent("codex·personal·sol 2", id: team.bob.agentID, formerNames: [team.bob.name])

    let resent = try await ledger.resend(
      original.id, book: team.book(replacing: team.bob, with: renamed), search: FakeSearch(), now: t0.addingTimeInterval(60))

    XCTAssertEqual(resent.message.recipientName, "codex·personal·sol 2")
    XCTAssertEqual(original.message.recipientName, team.bob.name)
  }

  /// ⟲ An expired message gets a fresh expiry: the delivery loop types it, where the old expiry would skip it.
  func testAnExpiredMessageIsSentAgainWithAFreshExpiry() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let expiry = MessageLimits.standard.expiry
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let expired = try await ledger.expireDue(now: t0.addingTimeInterval(expiry))
    XCTAssertEqual(expired, [sent.id])
    let clock = TestClock(t0.addingTimeInterval(expiry + 60))

    let resent = try await ledger.resend(sent.id, book: team.book, search: FakeSearch(), now: clock.now)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let outcome = try await driver(ledger, FakeInjector(), board, clock: clock).step(team.bob.agentID)

    XCTAssertEqual(resent.message.expiresAt, clock.now.addingTimeInterval(expiry))
    guard case .typed(let attempt) = outcome else { return XCTFail("expected typed, got \(outcome)") }
    XCTAssertEqual(attempt.messageID, resent.id)
    let original = await state(ledger, sent.id)
    XCTAssertEqual(original, .expired)
  }

  /// ⟲ A double click stores one message: two Send Agains at once, one stored, the other refused by name.
  func testTwoSendAgainsAtOnceStoreOneMessage() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)

    async let first = resendResult(ledger, original.id, book: team.book)
    async let second = resendResult(ledger, original.id, book: team.book)
    let results = await [first, second]

    let stored = results.compactMap { try? $0.get() }
    XCTAssertEqual(stored.count, 1)
    let refusals = results.compactMap { result -> ResendRefusal? in
      guard case .failure(let error) = result else { return nil }
      return error as? ResendRefusal
    }
    XCTAssertEqual(refusals, [.alreadyResent(as: try XCTUnwrap(stored.first).id)])
    let resends = await ledger.snapshot.messages.filter { $0.message.resentFrom == original.id }
    XCTAssertEqual(resends.map(\.id), stored.map(\.id))
  }

  /// ⟲ Only a failed or expired message is sent again: every other state, and an unknown id, is refused.
  func testOnlyAFailedOrExpiredMessageCanBeSentAgain() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let messages = try await oneInEachOtherState(ledger, team)

    for (message, expected) in messages {
      let now = await state(ledger, message.id)
      XCTAssertEqual(now, expected, "the fixture")
      await XCTAssertResendRefusal(.wrongState(expected)) {
        _ = try await ledger.resend(message.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
      }
    }
    await XCTAssertResendRefusal(.unknownMessage) {
      _ = try await ledger.resend(UUID(), book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    }
    let count = await ledger.snapshot.messages.count
    XCTAssertEqual(count, messages.count, "a refused Send Again stored something")
  }

  /// ⟲ The same pane only: a recipient that is no live agent of the project now — its pane closed, or another
  /// agent took its place under the same name — is refused, and nothing is stored.
  func testSendAgainIsRefusedWhenThePaneIsGoneOrReplaced() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let gone = AgentAddressBook(project: team.alice.project, agents: [team.alice, team.carol])
    let replaced = AgentAddressBook(project: team.alice.project, agents: [team.alice, makeAgent(team.bob.name), team.carol])

    for book in [gone, replaced] {
      await XCTAssertResendRefusal(.recipientGone(name: team.bob.name)) {
        _ = try await ledger.resend(original.id, book: book, search: FakeSearch(), now: t0.addingTimeInterval(60))
      }
    }

    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages.map(\.id), [original.id])
    XCTAssertNil(messages.first?.resentAs)
  }

  /// ⟲ The recipient's waiting cap applies: a full queue refuses it, and a place freed takes it.
  func testSendAgainIsRefusedWhileTheRecipientsQueueIsFull() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team, limits: limited(waiting: 2))
    let original = try await failed(ledger, team)
    try await send(ledger, from: team.alice, to: team.bob.name, body: "one", book: team.book)
    let second = try await send(ledger, from: team.carol, to: team.bob.name, body: "two", book: team.book)

    await XCTAssertResendRefusal(.recipientFull(name: team.bob.name, limit: 2)) {
      _ = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    }
    try await ledger.cancel(second.id, now: t0.addingTimeInterval(61))
    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(62))

    XCTAssertEqual(resent.message.resentFrom, original.id)
  }

  /// ⟲ The ledger is one project's: an address book of another project is refused.
  func testSendAgainIsRefusedForAnotherProjectsBook() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let otherRoot = URL(fileURLWithPath: "/private/tmp/commandos-messaging-tests/other", isDirectory: true)
    let other = makeAgent("claude·personal·opus 9", projectRoot: otherRoot)
    let book = AgentAddressBook(project: other.project, agents: [other])

    await XCTAssertResendRefusal(.wrongProject) {
      _ = try await ledger.resend(original.id, book: book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    }
  }

  /// ⟲ A text kept from before a body-rule change is checked by today's rules: too long now, it is refused.
  func testATextTodaysBodyRulesRefuseIsNotSentAgain() async throws {
    let team = Team()
    let journal = InMemoryEventJournal()
    let before = try await MessageLedger.load(project: team.alice.project, journal: journal, limits: limited(bodyBytes: 100))
    let original = try await failed(before, team, body: String(repeating: "a", count: 80))
    let now = try await MessageLedger.load(project: team.alice.project, journal: journal, limits: limited(bodyBytes: 50))

    await XCTAssertResendRefusal(.body(.tooLong(bytes: 80, limit: 50))) {
      _ = try await now.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    }
  }

  /// ⟲ The agent's own sends for the hour are its own: Chase's Send Again neither needs one nor uses one.
  func testAResendNeitherUsesNorCountsTheSendersSends() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team, limits: limited(sends: 2))
    let first = try await send(ledger, from: team.alice, to: team.bob.name, body: "one", book: team.book)
    let second = try await send(ledger, from: team.alice, to: team.bob.name, body: "two", book: team.book)
    try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(5))
    await XCTAssertRefusal(.tooManySends(limit: 2)) {
      try await send(ledger, from: team.alice, to: team.carol.name, book: team.book, at: t0.addingTimeInterval(6))
    }

    _ = try await ledger.resend(first.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    _ = try await ledger.resend(second.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(61))
    // An hour after the first two sends, the two resends are still in the hour: they don't count.
    let next = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book, at: t0.addingTimeInterval(3601))

    XCTAssertEqual(next.state, .queued)
  }

  /// ⟲ A failed resend is a failed message of its own: it can be sent again, once; the first original can't.
  func testAResendThatFailsCanBeSentAgainAndTheOriginalCannot() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(70))

    let again = try await ledger.resend(resent.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(80))

    XCTAssertEqual(again.message.resentFrom, resent.id)
    await XCTAssertResendRefusal(.alreadyResent(as: resent.id)) {
      _ = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(90))
    }
    await XCTAssertResendRefusal(.alreadyResent(as: again.id)) {
      _ = try await ledger.resend(resent.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(91))
    }
  }

  /// The ask's check is the write's: whatever `resendRefusal` says, `resend` does.
  func testTheAsksCheckIsTheWritesCheck() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let waiting = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)
    let gone = AgentAddressBook(project: team.alice.project, agents: [team.alice, team.carol])
    let cases: [(UUID, AgentAddressBook)] = [(waiting.id, team.book), (UUID(), team.book), (original.id, gone), (original.id, team.book)]

    for (id, book) in cases + [(original.id, team.book)] {
      let check = await ledger.snapshot.resendRefusal(of: id, liveAgents: Set(book.agents.map(\.agentID)))
      let written = await resendResult(ledger, id, book: book)
      switch written {
      case .success: XCTAssertNil(check, "the check refused what the write stored")
      case .failure(let error): XCTAssertEqual(check, error as? ResendRefusal)
      }
    }
    let final = await ledger.snapshot.message(original.id)
    XCTAssertNotNil(final?.resentAs, "the open case stored it; the case after it was refused as sent")
  }

  /// The words of each refusal, as Corc's bubble and the Messages sheet show them.
  func testTheRefusalsInPlainWords() {
    let words: [(ResendRefusal, String)] = [
      (.unknownMessage, "There is no such message."),
      (.wrongState(.uncertain), "Only a failed or expired message can be sent again."),
      (.alreadyResent(as: UUID()), "This message was already sent again."),
      (.wrongProject, "I can't send messages between projects."),
      (.recipientGone(name: "api"), "Pane \"api\" is gone. The message can't be sent there again."),
      (.body(.tooLong(bytes: 80, limit: 50)), "The message is 80 bytes; the limit is 50."),
      (.recipientFull(name: "api", limit: 10), "Pane \"api\" already has 10 messages waiting. Try again later."),
      (.reachedAfterAll(name: "api"), "That message reached pane \"api\" after all."),
      (
        .notChecked("Corc can't read this session's prompt records."),
        "Not sent again: Corc can't read this session's prompt records. I send a message again only after a search."
      ),
    ]
    for (refusal, text) in words { XCTAssertEqual(refusal.description, text) }
  }

  // MARK: The ledger file and the fold

  /// ⟲ The link survives a reopen of the ledger file, both ways.
  func testTheLedgerFileKeepsTheLinkBothWays() async throws {
    let scratch = try Scratch()
    defer { scratch.remove() }
    let layout = try AgentDataLayout(dataFolder: scratch.url.appendingPathComponent("data", isDirectory: true))
    let team = Team()
    let writer = try await MessageLedger.open(layout: layout, project: team.alice.project)
    let original = try await failed(writer, team)
    let resent = try await writer.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))
    await writer.close()

    let reopened = try await MessageLedger.open(layout: layout, project: team.alice.project)
    let state = await reopened.snapshot

    XCTAssertEqual(state.message(resent.id)?.message.resentFrom, original.id)
    XCTAssertEqual(state.message(original.id)?.resentAs, resent.id)
    XCTAssertEqual(state.resendRefusal(of: original.id, liveAgents: [team.bob.agentID]), .alreadyResent(as: resent.id))
  }

  /// The event's file form: `resentFrom` on a resend; an agent's own send, and every event from before, has no
  /// such key and reads as no link.
  func testOnlyAResendsEventCarriesTheKey() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let resent = try await ledger.resend(original.id, book: team.book, search: FakeSearch(), now: t0.addingTimeInterval(60))

    let plain = try LedgerEvent(at: t0, change: .queued(original.message)).encoded()
    let linked = LedgerEvent(at: t0, change: .queued(resent.message))
    let decoded = try LedgerEvent.decode(try linked.encoded(), revision: 1)

    XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("resentFrom"))
    XCTAssertEqual(decoded, linked)
    guard case .queued(let message) = decoded.change else { return XCTFail("not a queued event") }
    XCTAssertEqual(message.resentFrom, original.id)
  }

  /// ⟲ The fold takes a resend only as the same message — same recipient, sender, text and hop — under its own wire
  /// and request ids, of a failed or expired message, once. Anything else is an illegal ledger.
  func testTheFoldRefusesAResendThatIsNotTheSameMessageOnce() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let open = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)
    let state = await ledger.snapshot
    let otherText = try MessageBody.make("Another text.").get()
    let bad: [(String, QueuedMessage)] = [
      ("an unknown original", copy(original, resentFrom: UUID())),
      ("an open original", copy(open, resentFrom: open.id)),
      ("another recipient", copy(original, recipient: team.carol.agentID)),
      ("another sender", copy(original, sender: team.carol.ref)),
      ("another text", copy(original, body: otherText)),
      ("the original's wire id", copy(original, wireID: original.wireID)),
      ("the original's request id", copy(original, requestID: original.message.requestID)),
      ("another hop", copy(original, hop: original.hop + 1)),
    ]

    for (name, message) in bad {
      XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .queued(message))), name) { error in
        guard case LedgerError.illegal = error else { return XCTFail("\(name): \(error)") }
      }
    }
    let good = copy(original)
    let once = try state.applying(LedgerEvent(at: t0, change: .queued(good)))
    XCTAssertEqual(once.message(original.id)?.resentAs, good.id)
    XCTAssertThrowsError(try once.applying(LedgerEvent(at: t0, change: .queued(copy(original)))), "a second resend") { error in
      guard case LedgerError.illegal = error else { return XCTFail("a second resend: \(error)") }
    }
  }

  // MARK: Helpers

  /// The message `message` sent again, with one field changed.
  private func copy(
    _ message: LedgerMessage, wireID: MessageWireID? = nil, requestID: UUID = UUID(), sender: AgentRef? = nil,
    recipient: AgentID? = nil, body: MessageBody? = nil, hop: Int? = nil, resentFrom: UUID? = nil
  ) -> QueuedMessage {
    let id = UUID()
    return QueuedMessage(
      id: id, wireID: wireID ?? MessageWireID.make(for: id, avoiding: [message.wireID]), requestID: requestID,
      sender: sender ?? message.sender, senderName: message.message.senderName, recipient: recipient ?? message.recipient,
      recipientName: message.message.recipientName, body: body ?? message.body, hop: hop ?? message.hop,
      expiresAt: t0.addingTimeInterval(MessageLimits.standard.expiry), resentFrom: resentFrom ?? message.id)
  }

  /// One message to each recipient in every state but Failed and Expired.
  private func oneInEachOtherState(_ ledger: MessageLedger, _ team: Team) async throws -> [(LedgerMessage, MessageState)] {
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let loop = driver(ledger, FakeInjector(), board)
    func typed(_ text: String) async throws -> LedgerMessage {
      let message = try await send(ledger, from: team.alice, to: team.bob.name, body: text, book: team.book)
      _ = try await loop.step(team.bob.agentID)
      return message
    }
    let queued = try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)
    let delivered = try await typed("one")
    try await ledger.record(try await promptRecord(of: delivered, in: ledger, by: team.bob, at: t0.addingTimeInterval(1)))
    let acknowledged = try await typed("two")
    try await ledger.record(try await promptRecord(of: acknowledged, in: ledger, by: team.bob, at: t0.addingTimeInterval(2)))
    _ = try await ledger.acknowledge(acknowledged.wireID.display, by: team.bob.ref, now: t0.addingTimeInterval(3))
    let uncertain = try await typed("three")
    try await ledger.markUnconfirmed(uncertain.id, now: t0.addingTimeInterval(4))
    let typing = try await typed("four")
    let cancelled = try await send(ledger, from: team.carol, to: team.alice.name, book: team.book)
    try await ledger.cancel(cancelled.id, now: t0.addingTimeInterval(5))
    return [
      (queued, .queued), (typing, .typing), (delivered, .delivered), (acknowledged, .acknowledged),
      (uncertain, .uncertain), (cancelled, .cancelled),
    ]
  }
}

// MARK: Shared by the Send Again tests

/// Alice → Bob, failed while Bob had no pane (`recipientGone`, at t0 + 5). `team.book` still holds Bob: he is
/// live again (relaunched, his project reopened).
func failed(
  _ ledger: MessageLedger, _ team: Team, body: String = "Please review the migration CSV."
) async throws -> LedgerMessage {
  let message = try await send(ledger, from: team.alice, to: team.bob.name, body: body, book: team.book)
  try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(5))
  let closed = await ledger.state(of: message.id)
  return try XCTUnwrap(closed)
}

/// What `resend` returned or threw.
func resendResult(_ ledger: MessageLedger, _ id: UUID, book: AgentAddressBook) async -> Result<LedgerMessage, any Error> {
  do {
    return .success(try await ledger.resend(id, book: book, search: FakeSearch(), now: t0.addingTimeInterval(60)))
  } catch {
    return .failure(error)
  }
}

/// Standard limits with a few changed.
func limited(waiting: Int = 10, sends: Int = 30, turns: Int = 10, bodyBytes: Int = 16 * 1024) -> MessageLimits {
  let standard = MessageLimits.standard
  return MessageLimits(
    maximumBodyBytes: bodyBytes, sendsPerWindow: sends, sendWindow: standard.sendWindow, waitingPerRecipient: waiting,
    expiry: standard.expiry, maximumHop: standard.maximumHop, messageTurnsInARow: turns, readPage: standard.readPage,
    maximumReadPage: standard.maximumReadPage)
}

func XCTAssertResendRefusal(
  _ expected: ResendRefusal, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void
) async {
  do {
    try await body()
    XCTFail("expected \(expected)", file: file, line: line)
  } catch let refusal as ResendRefusal {
    XCTAssertEqual(refusal, expected, file: file, line: line)
  } catch {
    XCTFail("unexpected \(error)", file: file, line: line)
  }
}
