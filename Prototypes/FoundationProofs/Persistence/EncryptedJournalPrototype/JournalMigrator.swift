import Foundation
import GRDB

/// Owns the journal's schema migration history. GRDB's `DatabaseMigrator` records applied
/// migrations in its own bookkeeping table, so `migrate` is idempotent — re-running a fully
/// migrated database applies nothing.
///
/// Sub-task 3a registers the base schema (streams of append-only events with per-record checksum
/// columns). WAL journaling comes from opening a `DatabasePool`, and `foreign_keys=ON` from the
/// journal's `Configuration` — neither is set by a migration. Sub-task 3b adds the
/// FTS-over-redacted-projection migration. No migration is ever mutated after it ships; a change is
/// always a new migration.
public struct JournalMigrator {
  public init() {}

  /// Builds the configured migrator. Sub-task 3a registers `"v1-base"`; 3b appends the FTS migration.
  public func makeMigrator() -> DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1-base") { db in
      try db.create(table: "event") { t in
        t.column("streamID", .text).notNull()
        t.column("revision", .integer).notNull()
        t.column("commandID", .text).notNull()
        t.column("payload", .blob).notNull()
        t.column("checksum", .text).notNull()
        t.column("appendedAt", .text).notNull()
        t.primaryKey(["streamID", "revision"])
      }
      try db.create(
        index: "event_stream_command", on: "event", columns: ["streamID", "commandID"])
    }
    migrator.registerMigration("v2-fts") { db in
      // The redacted projection: one row per event holding only redaction-safe searchable text.
      try db.create(table: "projection") { t in
        t.column("streamID", .text).notNull()
        t.column("revision", .integer).notNull()
        t.column("redactedText", .text).notNull()
        t.primaryKey(["streamID", "revision"])
        t.foreignKey(["streamID", "revision"], references: "event")
      }
      // Full-text index over the redacted projection text only. streamID/revision are stored
      // unindexed so a match maps back to its stream without indexing any event body.
      try db.execute(
        sql: """
          CREATE VIRTUAL TABLE projection_fts USING fts5(
            redactedText, streamID UNINDEXED, revision UNINDEXED
          )
          """)
    }
    return migrator
  }
}
