import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// review-msg1 SHOULD-1: a message typed before it failed or expired — a Retry put it back in the queue, or a hop
/// wrote nothing — may have reached its pane after all: a record that arrived while it waited again was not
/// counted. Send Again searches the recipient's records for its last attempt first, as Retry does.
final class ResendSearchTests: XCTestCase {
  /// ⟲ The review's path: typed once, not confirmed, Retry found nothing and put it back, held, its first attempt's
  /// record arrives late (dropped), it expires. Send Again searches: found → refused, nothing stored or typed.
  /// Found nothing → stored, and typed once more.
  func testATypedRetriedThenExpiredMessageIsSearchedBeforeItGoesAgain() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector()
    let loop = driver(ledger, injector, board)
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await loop.step(team.bob.agentID)
    try await ledger.markUnconfirmed(sent.id, now: t0.addingTimeInterval(10))
    _ = try await ledger.retry(sent.id, search: FakeSearch(), now: t0.addingTimeInterval(20))
    await board.set(holding(team.bob, .agentWorking))
    _ = try await loop.step(team.bob.agentID)
    try await ledger.record(try await promptRecord(of: sent, in: ledger, by: team.bob, at: t0.addingTimeInterval(30)))
    let waiting = await state(ledger, sent.id)
    XCTAssertEqual(waiting, .queued, "the late record was counted: the path needs it dropped")
    let expired = try await ledger.expireDue(now: t0.addingTimeInterval(MessageLimits.standard.expiry))
    XCTAssertEqual(expired, [sent.id])
    let closed = await ledger.state(of: sent.id)
    let firstAttempt = try XCTUnwrap(closed?.lastAttempt)
    let found = SearchLog(.found(at: t0.addingTimeInterval(30)))
    let later = t0.addingTimeInterval(MessageLimits.standard.expiry + 60)

    await XCTAssertResendRefusal(.reachedAfterAll(name: team.bob.name)) {
      _ = try await ledger.resend(sent.id, book: team.book, search: found, now: later)
    }

    let asked = await found.asked
    XCTAssertEqual(asked, [Asked(markers: firstAttempt.markers(of: sent.wireID), recipient: team.bob.ref, since: firstAttempt.at)])
    let stored = await ledger.snapshot.messages.map(\.id)
    XCTAssertEqual(stored, [sent.id], "a message that got there was stored again")
    let resent = try await ledger.resend(sent.id, book: team.book, search: SearchLog(.notFound), now: later)
    await board.set(ready(team.bob))
    let typed = try await loop.step(team.bob.agentID)
    guard case .typed(let attempt) = typed else { return XCTFail("expected typed, got \(typed)") }
    XCTAssertEqual(attempt.messageID, resent.id)
    let attempts = await injector.attempts
    XCTAssertEqual(attempts.map(\.messageID), [sent.id, resent.id])
  }

  /// ⟲ review-msg1 SHOULD-1b: a typed attempt, then a later attempt that wrote nothing (`returned`). The typed one
  /// is still searched — the one that wrote nothing is not — and its record refuses Send Again.
  func testAnAttemptThatWroteNothingNeverHidesTheTypedOne() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let (sent, attempts) = try await typedThenUnwritten(ledger, team)
    let search = NonceSearch(found: [attempts[0].bodyNonce])

    await XCTAssertResendRefusal(.reachedAfterAll(name: team.bob.name)) {
      _ = try await ledger.resend(sent.id, book: team.book, search: search, now: t0.addingTimeInterval(90_000))
    }

    let asked = await search.asked
    XCTAssertEqual(asked, [attempts[0].bodyNonce], "the unwritten attempt was searched, or the typed one was not")
    let stored = await ledger.snapshot.messages.map(\.id)
    XCTAssertEqual(stored, [sent.id])
  }

  /// The same path with no record found: it goes again, after a search of the typed attempt only.
  func testAnAttemptThatWroteNothingIsNotSearched() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let (sent, attempts) = try await typedThenUnwritten(ledger, team)
    let search = NonceSearch(found: [])

    let resent = try await ledger.resend(sent.id, book: team.book, search: search, now: t0.addingTimeInterval(90_000))

    XCTAssertEqual(resent.message.resentFrom, sent.id)
    let asked = await search.asked
    XCTAssertEqual(asked, [attempts[0].bodyNonce])
  }

  /// ⟲ Two typed attempts, a record of the FIRST only: refused. With no record at all, both are searched, each with
  /// its own nonce and time, oldest first. The fold keeps both across a reload.
  func testEveryTypedAttemptIsSearched() async throws {
    let team = Team()
    let journal = InMemoryEventJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let first = try await typeNotConfirmedAndRetry(sent, ledger, team, at: 10)
    let second = try await typeNotConfirmedAndRetry(sent, ledger, team, at: 20)
    _ = try await ledger.expireDue(now: t0.addingTimeInterval(MessageLimits.standard.expiry))
    let firstOnly = NonceSearch(found: [first.bodyNonce])

    await XCTAssertResendRefusal(.reachedAfterAll(name: team.bob.name)) {
      _ = try await ledger.resend(sent.id, book: team.book, search: firstOnly, now: t0.addingTimeInterval(90_000))
    }
    let none = SearchLog(.notFound)
    let resent = try await ledger.resend(sent.id, book: team.book, search: none, now: t0.addingTimeInterval(90_001))

    XCTAssertEqual(resent.message.resentFrom, sent.id)
    let asked = await none.asked
    XCTAssertEqual(asked.map(\.markers.bodyNonce), [first.bodyNonce, second.bodyNonce])
    XCTAssertEqual(asked.map(\.since), [first.at, second.at])
    let reloaded = try await MessageLedger.load(project: team.alice.project, journal: journal)
    let kept = await reloaded.state(of: sent.id)?.typedAttempts
    XCTAssertEqual(kept, [first, second])
  }

  /// ⟲ Records that can't be searched: nothing is typed again on a guess.
  func testRecordsThatCantBeSearchedRefuseIt() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await typeNotConfirmedAndRetry(sent, ledger, team, at: 10)
    try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(30))
    let reason = "Corc can't read this session's prompt records."

    await XCTAssertResendRefusal(.notChecked(reason)) {
      _ = try await ledger.resend(sent.id, book: team.book, search: SearchLog(.unavailable(reason)), now: t0.addingTimeInterval(60))
    }
    let stored = await ledger.snapshot.messages.map(\.id)
    XCTAssertEqual(stored, [sent.id])
  }

  /// The preface alone means the text never arrived: it goes again, as after Retry.
  func testAPrefaceOnlyRecordSendsItAgain() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    _ = try await typeNotConfirmedAndRetry(sent, ledger, team, at: 10)
    try await ledger.recipientGone(team.bob.agentID, reason: .recipientGone, now: t0.addingTimeInterval(30))

    let resent = try await ledger.resend(
      sent.id, book: team.book, search: SearchLog(.prefaceOnly(at: t0.addingTimeInterval(1))), now: t0.addingTimeInterval(60))

    XCTAssertEqual(resent.message.resentFrom, sent.id)
  }

  /// A message never typed has no record to look for: no search.
  func testAMessageNeverTypedIsNotSearched() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let original = try await failed(ledger, team)
    let search = SearchLog(.found(at: t0))

    let resent = try await ledger.resend(original.id, book: team.book, search: search, now: t0.addingTimeInterval(60))

    XCTAssertEqual(resent.message.resentFrom, original.id)
    let asked = await search.asked
    XCTAssertEqual(asked, [])
  }

  /// A rotated attempt the injector then says it never wrote goes back to the queue: no bytes, so it is not kept.
  func testARotatedAttemptThatWroteNothingIsNotKept() async throws {
    let team = Team()
    let ledger = try await memoryLedger(team)
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    guard case .type(let attempt) = DeliveryPlanner.next(for: ready(team.bob), in: await ledger.snapshot, now: t0) else {
      return XCTFail("nothing to type")
    }
    try await ledger.beginTyping(attempt, activeGeneration: team.bob.ref.generation, now: t0)
    let successor = makeAgent(team.bob.name, id: team.bob.agentID, generation: 2)
    _ = try await ledger.cutover(team.bob.agentID, to: successor.ref, now: t0.addingTimeInterval(1))
    let rotated = await ledger.state(of: sent.id)

    try await ledger.finishTyping(attempt, result: .notWritten("the pane changed"), now: t0.addingTimeInterval(2))

    XCTAssertEqual(rotated?.uncertainReason, .rotated)
    XCTAssertEqual(rotated?.typedAttempts.count, 1, "a rotated attempt may have written")
    let returned = await ledger.state(of: sent.id)
    XCTAssertEqual(returned?.state, .queued)
    XCTAssertEqual(returned?.typedAttempts, [])
  }

  // MARK: Paths

  /// One attempt of `message` into Bob, typed and submitted, not confirmed in the window, then Retry's search found
  /// nothing: it waits again. Returns the attempt.
  private func typeNotConfirmedAndRetry(
    _ message: LedgerMessage, _ ledger: MessageLedger, _ team: Team, at seconds: TimeInterval
  ) async throws -> DeliveryAttemptRecord {
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let clock = TestClock(t0.addingTimeInterval(seconds))
    let typed = try await driver(ledger, FakeInjector(), board, clock: clock).step(team.bob.agentID)
    guard case .typed = typed else {
      XCTFail("expected typed, got \(typed)")
      throw HopFailed()
    }
    try await ledger.markUnconfirmed(message.id, now: t0.addingTimeInterval(seconds + 5))
    _ = try await ledger.retry(message.id, search: FakeSearch(), now: t0.addingTimeInterval(seconds + 6))
    let after = await ledger.state(of: message.id)
    return try XCTUnwrap(after?.lastAttempt)
  }

  /// The review's path: attempt 1 typed, not confirmed, Retry found nothing; attempt 2's typing record, then the
  /// injector wrote nothing (`returned`); then it expired. Returns the message and both attempts.
  private func typedThenUnwritten(
    _ ledger: MessageLedger, _ team: Team
  ) async throws -> (LedgerMessage, [DeliveryAttemptRecord]) {
    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
    let typed = try await typeNotConfirmedAndRetry(sent, ledger, team, at: 10)
    let board = StatusBoard()
    await board.set(ready(team.bob))
    let injector = FakeInjector([.success(.notWritten("the pane changed"))])
    let unwritten = try await driver(ledger, injector, board, clock: TestClock(t0.addingTimeInterval(20))).step(team.bob.agentID)
    guard case .notWritten(let attempt, _) = unwritten else {
      XCTFail("expected not written, got \(unwritten)")
      throw HopFailed()
    }
    _ = try await ledger.expireDue(now: t0.addingTimeInterval(MessageLimits.standard.expiry))
    let after = await ledger.state(of: sent.id)
    let closed = try XCTUnwrap(after)
    XCTAssertEqual(closed.state, .expired)
    XCTAssertEqual(closed.lastAttempt?.bodyNonce, attempt.bodyNonce, "the unwritten attempt is the last one")
    XCTAssertEqual(closed.typedAttempts, [typed])
    let second = try XCTUnwrap(closed.lastAttempt)
    return (closed, [typed, second])
  }
}

/// A search that finds the attempts whose nonce it holds, and keeps the nonces it was asked for, in order.
actor NonceSearch: RecordedPromptSearching {
  private let found: Set<BodyNonce>
  private(set) var asked: [BodyNonce] = []

  init(found: Set<BodyNonce>) {
    self.found = found
  }

  func search(for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date) async -> PromptSearchResult {
    asked.append(markers.bodyNonce)
    return found.contains(markers.bodyNonce) ? .found(at: since) : .notFound
  }
}

struct Asked: Equatable {
  let markers: DeliveryMarkers
  let recipient: AgentRef
  let since: Date
}

/// A search that answers one result and keeps what it was asked.
actor SearchLog: RecordedPromptSearching {
  private let answer: PromptSearchResult
  private(set) var asked: [Asked] = []

  init(_ answer: PromptSearchResult) {
    self.answer = answer
  }

  func search(for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date) async -> PromptSearchResult {
    asked.append(Asked(markers: markers, recipient: recipient, since: since))
    return answer
  }
}
