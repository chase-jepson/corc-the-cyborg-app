import GRDB
import PersistencePrototype
import XCTest

/// Sub-task 3b: full-text search over the redacted projection only.
///
/// The FTS index is built solely from redacted projection text produced in the same transaction as
/// the append. The seeded sentinel is redacted away, so it is neither searchable nor present in any
/// FTS shadow table; a surviving redacted term still finds its stream.
final class RedactionSearchTests: PersistenceProofCase {
  func testFTSSearchesOnlyRedactedProjectionNotRawBody() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let sentinel = makeProofSentinel()
    let key = try resolveProofKeyOrBlock(account: account).key
    let stream = UUID()

    let journal = try EncryptedJournal(
      databaseURL: url, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    _ = try await journal.append(
      streamID: stream, expectedRevision: 0, commandID: UUID(),
      events: [Data("quarterly \(sentinel) invoice".utf8)])

    let sentinelHits = try await journal.search("\"\(sentinel)\"")
    XCTAssertTrue(sentinelHits.isEmpty, "the redacted-away sentinel matches nothing")

    let termHits = try await journal.search("invoice")
    XCTAssertEqual(termHits, [stream], "a surviving redacted-projection term finds the stream")
  }

  func testFTSShadowTablesContainNoUnredactedSentinel() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let sentinel = makeProofSentinel()
    let sentinelBytes = Data(sentinel.utf8)
    let key = try resolveProofKeyOrBlock(account: account).key

    let journal = try EncryptedJournal(
      databaseURL: url, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    _ = try await journal.append(
      streamID: UUID(), expectedRevision: 0, commandID: UUID(),
      events: [Data("quarterly \(sentinel) invoice".utf8)])

    // Dump the FTS5 shadow tables through the decrypted connection; none may hold the raw sentinel.
    let raw = try DatabasePool(path: url.path, configuration: keyedConfiguration(key))
    try await raw.read { db in
      let shadowTables = try String.fetchAll(
        db, sql: "SELECT name FROM sqlite_master WHERE name LIKE 'projection\\_fts%' ESCAPE '\\'")
      XCTAssertFalse(shadowTables.isEmpty, "the FTS shadow tables exist")
      for table in shadowTables {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"")
        for row in rows {
          XCTAssertFalse(
            Self.rowContains(row, sentinelBytes),
            "FTS shadow table \(table) must not contain the unredacted sentinel")
        }
      }
    }
  }
}
