import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #2: one `EventJournal` contract, run against both conformers ⟲. A subclass supplies the journal;
/// this base runs no tests of its own.
class EventJournalConformance: XCTestCase {
  let stream = JournalStream.lineage

  func makeJournal() throws -> any EventJournal {
    throw XCTSkip("EventJournalConformance is run through its subclasses")
  }

  override class var defaultTestSuite: XCTestSuite {
    self == EventJournalConformance.self ? XCTestSuite(name: "EventJournalConformance") : super.defaultTestSuite
  }

  func testAppendAssignsContiguousRevisionsAndReadReturnsAfter() async throws {
    let journal = try makeJournal()
    let first = try await journal.append(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let second = try await journal.append(
      stream: stream, expectedRevision: 1, commandID: UUID(), events: [bytes("b"), bytes("c")])
    XCTAssertEqual(first, 1...1)
    XCTAssertEqual(second, 2...3)

    let all = try await journal.read(stream: stream, after: 0)
    XCTAssertEqual(all.map(\.revision), [1, 2, 3])
    XCTAssertEqual(all.map { text($0.payload) }, ["a", "b", "c"])
    XCTAssertEqual(all.map(\.stream), [stream, stream, stream])
    XCTAssertEqual(all[1].commandID, all[2].commandID)
    let afterOne = try await journal.read(stream: stream, after: 1)
    let afterHead = try await journal.read(stream: stream, after: 3)
    let pastHead = try await journal.read(stream: stream, after: 9)
    let head = try await journal.head(of: stream)
    XCTAssertEqual(afterOne.map(\.revision), [2, 3])
    XCTAssertEqual(afterHead, [])
    XCTAssertEqual(pastHead, [])
    XCTAssertEqual(head, 3)
  }

  /// ⟲ The CAS: an append at a revision that is no longer the head is refused, with the real head.
  func testStaleExpectedRevisionIsAConflictCarryingTheRealHead() async throws {
    let journal = try makeJournal()
    try await journal.append(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    do {
      try await journal.append(stream: stream, expectedRevision: 0, commandID: UUID(), events: [bytes("b")])
      XCTFail("a stale revision was accepted")
    } catch let error as JournalError {
      XCTAssertEqual(error, .revisionConflict(expected: 0, actual: 1))
    }
    let kept = try await journal.read(stream: stream, after: 0)
    XCTAssertEqual(kept.map { text($0.payload) }, ["a"])
  }

  /// ⟲ I1: two contenders at one revision — exactly one wins, every round.
  func testTwoContendersAtOneRevisionHaveExactlyOneWinner() async throws {
    let journal = try makeJournal()
    for round in 0..<10 {
      let head = try await journal.head(of: stream)
      async let left = Self.attempt(journal, at: head, payload: "left \(round)")
      async let right = Self.attempt(journal, at: head, payload: "right \(round)")
      let outcomes = await [left, right]
      XCTAssertEqual(outcomes.filter { $0 == .won(head + 1) }.count, 1, "round \(round): \(outcomes)")
      XCTAssertEqual(outcomes.filter { $0 == .conflict(actual: head + 1) }.count, 1, "round \(round): \(outcomes)")
    }
    let finalHead = try await journal.head(of: stream)
    XCTAssertEqual(finalHead, 10)
  }

  /// ⟲ Idempotent replay: a commandID the stream holds adds nothing and returns its first range — even
  /// after the head moved on, and even with a stale expected revision.
  func testReplayedCommandIDAddsNothingAndReturnsTheOriginalRange() async throws {
    let journal = try makeJournal()
    let command = UUID()
    let original = try await journal.append(
      stream: stream, expectedRevision: 0, commandID: command, events: [bytes("a"), bytes("b")])
    try await journal.append(stream: stream, expectedRevision: 2, commandID: UUID(), events: [bytes("c")])

    let replay = try await journal.append(stream: stream, expectedRevision: 0, commandID: command, events: [bytes("a"), bytes("b")])
    XCTAssertEqual(replay, original)
    let head = try await journal.head(of: stream)
    let all = try await journal.read(stream: stream, after: 0)
    XCTAssertEqual(head, 3)
    XCTAssertEqual(all.map { text($0.payload) }, ["a", "b", "c"])
  }

  /// ⟲ A reused commandID with other events is not a replay: it is refused and nothing is written.
  func testAReusedCommandIDWithOtherEventsIsRefused() async throws {
    let journal = try makeJournal()
    let command = UUID()
    try await journal.append(stream: stream, expectedRevision: 0, commandID: command, events: [bytes("cutover A")])
    do {
      try await journal.append(stream: stream, expectedRevision: 1, commandID: command, events: [bytes("something else")])
      XCTFail("a reused command id with other events was accepted")
    } catch let error as JournalError {
      XCTAssertEqual(error, .commandReused)
    }
    let all = try await journal.read(stream: stream, after: 0)
    XCTAssertEqual(all.map { text($0.payload) }, ["cutover A"])
  }

  func testEmptyAndOversizedAppendsAreRefused() async throws {
    let journal = try makeJournal()
    do {
      try await journal.append(stream: stream, expectedRevision: 0, commandID: UUID(), events: [])
      XCTFail("an empty append was accepted")
    } catch let error as JournalError {
      XCTAssertEqual(error, .emptyEvents)
    }
    let tooLarge = Data(count: JournalLimits.maximumAppendBytes + 1)
    do {
      try await journal.append(stream: stream, expectedRevision: 0, commandID: UUID(), events: [tooLarge])
      XCTFail("an oversized append was accepted")
    } catch let error as JournalError {
      XCTAssertEqual(error, .appendTooLarge(bytes: tooLarge.count, limit: JournalLimits.maximumAppendBytes))
    }
    let head = try await journal.head(of: stream)
    XCTAssertEqual(head, 0)
  }

  /// Each stream counts its own revisions and its own commands.
  func testStreamsAreIndependent() async throws {
    let journal = try makeJournal()
    let other = try XCTUnwrap(JournalStream("other"))
    let command = UUID()
    try await journal.append(stream: stream, expectedRevision: 0, commandID: command, events: [bytes("a")])
    let elsewhere = try await journal.append(stream: other, expectedRevision: 0, commandID: command, events: [bytes("x")])
    XCTAssertEqual(elsewhere, 1...1)
    let otherRecords = try await journal.read(stream: other, after: 0)
    let unwrittenHead = try await journal.head(of: try XCTUnwrap(JournalStream("never-written")))
    XCTAssertEqual(otherRecords.map { text($0.payload) }, ["x"])
    XCTAssertEqual(unwrittenHead, 0)
  }

  enum Outcome: Equatable {
    case won(UInt64)
    case conflict(actual: UInt64)
    case failed(String)
  }

  private static func attempt(_ journal: any EventJournal, at head: UInt64, payload: String) async -> Outcome {
    let stream = JournalStream.lineage
    do {
      let range = try await journal.append(stream: stream, expectedRevision: head, commandID: UUID(), events: [bytes(payload)])
      return .won(range.lowerBound)
    } catch JournalError.revisionConflict(_, let actual) {
      return .conflict(actual: actual)
    } catch {
      return .failed(String(describing: error))
    }
  }
}

final class InMemoryEventJournalConformanceTests: EventJournalConformance {
  override func makeJournal() throws -> any EventJournal {
    InMemoryEventJournal()
  }
}

final class FileEventJournalConformanceTests: EventJournalConformance {
  private var scratch: Scratch?
  private var journal: FileEventJournal?

  override func makeJournal() throws -> any EventJournal {
    let scratch = try Scratch()
    self.scratch = scratch
    let journal = try FileEventJournal.open(folder: scratch.folder("journal"), lockFile: scratch.file("agent.lock"))
    XCTAssertEqual(journal.access, .writer)
    self.journal = journal
    return journal
  }

  override func tearDown() {
    journal?.close()
    scratch?.remove()
    super.tearDown()
  }
}
