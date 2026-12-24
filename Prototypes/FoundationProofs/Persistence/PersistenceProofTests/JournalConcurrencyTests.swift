import GRDB
import PersistencePrototype
import XCTest

/// Sub-task 3a: the append core of the encrypted journal.
///
/// Each behavior below has a named mutation control at its site in `EncryptedJournal.swift`
/// (`// MUTATION POINT n:`). Dropping the expected-revision comparison, accepting a duplicate
/// `commandID`, reading from `revision` instead of `revision + 1`, or skipping checksum verification
/// on read must each make exactly the named test fail.
///
/// The database opens unencrypted in 3a; the SQLCipher key seam is wired in 3b. Scratch/teardown
/// helpers live in `PersistenceProofCase`.
final class JournalConcurrencyTests: PersistenceProofCase {
  // MARK: - Behaviors

  // MUTATION POINT 1 (EncryptedJournal.append): the expected-revision comparison. Dropping it lets
  // both concurrent writers "succeed", losing an update — this test must then fail.
  func testConcurrentAppendsAtSameRevisionYieldExactlyOneWinnerAndATypedConflict() async throws {
    let journal = try makeJournal()
    let stream = UUID()

    let outcomes = await withTaskGroup(
      of: Result<ClosedRange<UInt64>, Error>.self
    ) { group -> [Result<ClosedRange<UInt64>, Error>] in
      for payload in [Data([0x41]), Data([0x42])] {
        group.addTask {
          await Self.attempt {
            try await journal.append(
              streamID: stream, expectedRevision: 0, commandID: UUID(), events: [payload])
          }
        }
      }
      var collected: [Result<ClosedRange<UInt64>, Error>] = []
      for await outcome in group { collected.append(outcome) }
      return collected
    }

    let successes = outcomes.compactMap { try? $0.get() }
    let failures = outcomes.compactMap { outcome -> Error? in
      if case .failure(let error) = outcome { return error } else { return nil }
    }

    XCTAssertEqual(successes.count, 1, "exactly one writer may win at the same expected revision")
    XCTAssertEqual(successes.first, 1...1, "the winner takes the contiguous revision range 1...1")
    XCTAssertEqual(failures.count, 1, "the loser must fail, not silently lose its update")
    XCTAssertEqual(
      failures.first as? JournalError,
      .revisionConflict(expected: 0, actual: 1),
      "the loser gets a typed conflict carrying the real stream head")

    // A retry at the corrected revision succeeds and extends the stream contiguously.
    let retry = try await journal.append(
      streamID: stream, expectedRevision: 1, commandID: UUID(), events: [Data([0x43])])
    XCTAssertEqual(retry, 2...2)
  }

  // MUTATION POINT 2 (EncryptedJournal.append): the duplicate-commandID idempotency guard. Removing
  // it re-applies the events on replay — this test must then fail.
  func testDuplicateCommandIDReturnsFirstRangeAndDoesNotReapply() async throws {
    let journal = try makeJournal()
    let stream = UUID()
    let command = UUID()
    let events = [Data([0x41]), Data([0x42])]

    let first = try await journal.append(
      streamID: stream, expectedRevision: 0, commandID: command, events: events)
    XCTAssertEqual(first, 1...2)

    // A replay of the same command — even at a now-stale expected revision — returns the original
    // range and appends nothing.
    let replay = try await journal.append(
      streamID: stream, expectedRevision: 0, commandID: command, events: events)
    XCTAssertEqual(replay, 1...2, "an idempotent replay returns the first range")

    let all = try await journal.read(streamID: stream, after: 0)
    XCTAssertEqual(all.map(\.revision), [1, 2], "no events were re-applied")
  }

  // MUTATION POINT 3 (EncryptedJournal.read): the `after` boundary. Reading from `revision` instead
  // of `revision + 1` duplicates the boundary record — this test must then fail.
  func testReadAfterReturnsContiguousTailWithoutLossOrDuplication() async throws {
    let journal = try makeJournal()
    let stream = UUID()
    _ = try await journal.append(
      streamID: stream, expectedRevision: 0, commandID: UUID(),
      events: [Data([1]), Data([2]), Data([3])])
    _ = try await journal.append(
      streamID: stream, expectedRevision: 3, commandID: UUID(),
      events: [Data([4]), Data([5])])

    let tail = try await journal.read(streamID: stream, after: 2)
    XCTAssertEqual(tail.map(\.revision), [3, 4, 5], "read(after: 2) returns exactly 3,4,5")
    XCTAssertEqual(tail.map(\.payload), [Data([3]), Data([4]), Data([5])])

    let past = try await journal.read(streamID: stream, after: 5)
    XCTAssertTrue(past.isEmpty, "reading past the head returns nothing")

    let otherStream = try await journal.read(streamID: UUID(), after: 0)
    XCTAssertTrue(otherStream.isEmpty, "streams are isolated")
  }

  // MUTATION POINT 4 (EncryptedJournal.read): per-record integrity verification on read. Skipping
  // the checksum comparison, or fabricating a date for an unparseable timestamp column, returns an
  // untrustworthy row instead of failing closed — this test must then fail.
  func testReadRejectsRowsFailingIntegrityValidation() async throws {
    let databaseURL = try makeDatabaseURL()
    let journal = try EncryptedJournal(databaseURL: databaseURL)
    let tamperedChecksumStream = UUID()
    let tamperedTimestampStream = UUID()
    for stream in [tamperedChecksumStream, tamperedTimestampStream] {
      _ = try await journal.append(
        streamID: stream, expectedRevision: 0, commandID: UUID(), events: [Data([0x41])])
      let clean = try await journal.read(streamID: stream, after: 0)
      XCTAssertEqual(clean.count, 1, "the untampered row reads back")
    }

    // Corrupt one row's checksum and another row's timestamp through a separate raw connection to
    // the unencrypted 3a database. Neither corruption may be read back as a trusted record.
    let raw = try DatabaseQueue(path: databaseURL.path)
    try await raw.write { db in
      try db.execute(
        sql: "UPDATE event SET checksum = 'deadbeef' WHERE streamID = ?",
        arguments: [tamperedChecksumStream.uuidString])
      try db.execute(
        sql: "UPDATE event SET appendedAt = 'not-a-timestamp' WHERE streamID = ?",
        arguments: [tamperedTimestampStream.uuidString])
    }

    for stream in [tamperedChecksumStream, tamperedTimestampStream] {
      await assertThrowsAsync {
        _ = try await journal.read(streamID: stream, after: 0)
      } verify: { error in
        guard let journalError = error as? JournalError, case .checksumMismatch = journalError else {
          return XCTFail("expected .checksumMismatch, got \(error)")
        }
      }
    }
  }

  func testMigratorRecordsHistoryAndReRunIsANoOp() async throws {
    let databaseURL = try makeDatabaseURL()
    let journal = try EncryptedJournal(databaseURL: databaseURL)
    let applied = try await journal.appliedMigrationIdentifiers()
    XCTAssertEqual(
      applied, ["v1-base", "v2-fts"], "the base and FTS migrations are recorded as applied")

    // Reopening the same database re-runs the migrator; it applies nothing and does not throw.
    let reopened = try await EncryptedJournal(databaseURL: databaseURL).appliedMigrationIdentifiers()
    XCTAssertEqual(reopened, applied, "re-running the migrator is a no-op")
  }

  func testAppendRejectsAnEmptyEventList() async throws {
    let journal = try makeJournal()
    await assertThrowsAsync {
      _ = try await journal.append(
        streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [])
    } verify: { error in
      XCTAssertEqual(error as? JournalError, .emptyEvents, "an empty append is rejected, not stored")
    }
  }

  // MARK: - Helpers

  private func makeJournal() throws -> EncryptedJournal {
    try EncryptedJournal(databaseURL: makeDatabaseURL())
  }
}
