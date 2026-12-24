import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// How the ledger writes to the journal (AgentStateCore's fixed contract): one command id per append and
/// never another write under it; a lost CAS planned again under a new id; an I/O error settled by reading
/// back; a refusal never retried.
final class LedgerCommitTests: XCTestCase {
  func testAWriteThatLostTheCASIsPlannedAgainUnderANewID() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    await journal.next(.outsiderWritesFirst(try outsideEvent(team)))

    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let appends = await journal.appends
    XCTAssertEqual(appends.count, 2, "one lost append, one that won")
    XCTAssertNotEqual(appends[0].commandID, appends[1].commandID, "a command id came back with other events")
    let stored = try await journal.read(stream: .ledger, after: 0)
    XCTAssertEqual(stored.count, 2, "the outsider's event and the message")
    let state = await ledger.snapshot
    XCTAssertEqual(state.message(sent.id)?.state, .queued)
    XCTAssertEqual(state.turns(of: team.carol.agentID), .ownerTurn)
  }

  func testNoCommandIDIsEverUsedForTwoDifferentWrites() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    let request = UUID()
    await journal.next(.failWithoutWriting)
    _ = try? await send(ledger, from: team.alice, to: team.bob.name, body: "first try", book: team.book, request: request)

    try await send(ledger, from: team.alice, to: team.bob.name, body: "first try", book: team.book, request: request)
    try await send(ledger, from: team.alice, to: team.bob.name, body: "first try", book: team.book, request: request)
    await XCTAssertRefusal(.requestReused) {
      try await send(ledger, from: team.alice, to: team.bob.name, body: "other text, same request", book: team.book, request: request)
    }
    await journal.next(.outsiderWritesFirst(try outsideEvent(team)))
    try await send(ledger, from: team.alice, to: team.carol.name, book: team.book)

    let appends = await journal.appends
    let byID = Dictionary(grouping: appends, by: \.commandID)
    for (id, uses) in byID {
      XCTAssertEqual(Set(uses.map(\.events)).count, 1, "command id \(id) carried two different writes")
    }
    let queued = try await journal.read(stream: .ledger, after: 0).filter { text($0.payload).contains(#""kind":"queued""#) }
    XCTAssertEqual(queued.count, 2, "one message per request")
  }

  func testAnAppendThatLandedBeforeAnIOErrorIsTheSameWriteNotAnError() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    await journal.next(.landThenFail)

    let sent = try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let state = await ledger.snapshot
    XCTAssertEqual(state.message(sent.id)?.state, .queued)
    let stored = try await journal.read(stream: .ledger, after: 0)
    XCTAssertEqual(stored.count, 1)
  }

  func testAnAppendThatFailedBeforeWritingThrowsAndChangesNothing() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    await journal.next(.failWithoutWriting)

    do {
      try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
      XCTFail("a failed write reported success")
    } catch let error as JournalError {
      XCTAssertEqual(error, FaultyJournal.ioError)
    }
    let messages = await ledger.snapshot.messages
    XCTAssertEqual(messages, [])
  }

  func testARefusalIsNeverRetried() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    let refusal = JournalError.changedOutside(path: "/private/tmp/ledger.log")
    await journal.next(.refuse(refusal))

    do {
      try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
      XCTFail("a refused write reported success")
    } catch let error as JournalError {
      XCTAssertEqual(error, refusal)
    }
    let appends = await journal.appends
    XCTAssertEqual(appends.count, 1, "a refused write was tried again")
  }

  func testAWriteThatKeepsLosingTheCASStopsAndSaysSo() async throws {
    let team = Team()
    let journal = FaultyJournal()
    let ledger = try await MessageLedger.load(project: team.alice.project, journal: journal)
    await journal.next(.outsiderWritesFirst(try outsideEvent(team)))
    await journal.next(.outsiderWritesFirst(try outsideEvent(team)))
    await journal.next(.outsiderWritesFirst(try outsideEvent(team)))

    do {
      try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)
      XCTFail("a write that lost every CAS reported success")
    } catch JournalError.revisionConflict {}
    let appends = await journal.appends
    XCTAssertEqual(appends.count, MessageLedger.commitAttempts)
  }

  private func outsideEvent(_ team: Team) throws -> Data {
    try LedgerEvent(at: t0, change: .keepDelivering(team.carol.agentID)).encoded()
  }

  private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
}

/// An in-memory journal whose next appends misbehave on cue: another writer gets in first, the write
/// lands and then reports an I/O error, it fails before writing, or it is refused. Records every append.
actor FaultyJournal: EventJournal {
  static let ioError = JournalError.ioFailed(path: "/private/tmp/ledger.log", code: EIO)

  enum Fault: Sendable {
    case outsiderWritesFirst(Data)
    case landThenFail
    case failWithoutWriting
    case refuse(JournalError)
  }

  struct Append: Sendable {
    let commandID: UUID
    let events: [Data]
  }

  private let inner = InMemoryEventJournal()
  private var faults: [Fault] = []
  private(set) var appends: [Append] = []

  func next(_ fault: Fault) { faults.append(fault) }

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    appends.append(Append(commandID: commandID, events: events))
    guard !faults.isEmpty else {
      return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
    }
    switch faults.removeFirst() {
    case .outsiderWritesFirst(let event):
      let head = try await inner.head(of: stream)
      try await inner.append(stream: stream, expectedRevision: head, commandID: UUID(), events: [event])
      return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
    case .landThenFail:
      try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
      throw Self.ioError
    case .failWithoutWriting:
      throw Self.ioError
    case .refuse(let error):
      throw error
    }
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 {
    try await inner.head(of: stream)
  }
}
