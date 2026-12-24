import Foundation
import GRDB
import Security

/// The approved persistence contract (foundation plan Task 3). Token-exact with the plan snippet.
public protocol ProofEventJournal: Sendable {
  func append(
    streamID: UUID,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) async throws -> ClosedRange<UInt64>

  func read(streamID: UUID, after revision: UInt64) async throws -> [EventRecord]
  func createBackup(at destination: URL) async throws -> BackupEnvelope
}

/// Typed errors surfaced by the journal. A conflict is a first-class, testable outcome — never a
/// silent lost update.
public enum JournalError: Error, Equatable {
  /// Optimistic-concurrency failure: the caller's `expectedRevision` did not match the stream head.
  case revisionConflict(expected: UInt64, actual: UInt64)
  /// A stored record failed integrity validation on read — a checksum column that did not match a
  /// recomputed canonical checksum, an unparseable identifier, or a corrupt timestamp column. The
  /// read fails closed rather than returning a fabricated or partially trusted record.
  case checksumMismatch(streamID: UUID, revision: UInt64)
  /// An append was requested with no events; a stream advance must carry at least one event.
  case emptyEvents
  /// The database could not be opened or decrypted with the supplied key. A wrong key fails closed
  /// here — the journal is never silently substituted with an empty database.
  case cannotOpenDatabase
  /// The database opened but failed its integrity check (a corrupt page), or its integrity could not
  /// be verified. The journal entered read-only recovery; `append` and `createBackup` are refused
  /// with this error and never acknowledged.
  case readOnlyRecovery
  /// The backup could not be written (for example, the destination could not be created or the
  /// page copy failed). Carries the underlying error's description. Fails closed rather than
  /// reporting a false success.
  case backupFailed(String)
}

/// A compiled-in fault point, enabled ONLY by the probe's environment. In a normal run the
/// environment variable is unset, so every injection site is a no-op. The fault probe
/// (`PersistenceFaultProbe`) sets the variable and the journal self-terminates at the named point,
/// letting the parent test assert crash-atomicity and exactly-once recovery.
public enum PersistenceFaultPoint: String, Sendable {
  /// Inside the append transaction, AFTER the event row is inserted but BEFORE the redacted
  /// projection is written. A SIGKILL here must leave the transaction fully rolled back (neither row).
  case betweenAppendAndProjection = "between-append-and-projection"
  /// AFTER the append transaction commits but BEFORE `append` returns its range to the caller. A
  /// SIGKILL here must leave the transaction fully present, and a same-`commandID` retry must return
  /// the original range (crash-safe exactly-once).
  case afterCommitBeforeAck = "after-commit-before-ack"
}

/// The fault-injection seam. Armed only when `COMMANDOS_PERSISTENCE_FAULT` names a fault point in
/// the current process's environment — which only the fault probe sets.
public enum PersistenceFault {
  public static let environmentKey = "COMMANDOS_PERSISTENCE_FAULT"

  /// The armed point for THIS process, read once. Nil (no-op) in every normal test/app run.
  static let armedPoint: PersistenceFaultPoint? =
    PersistenceFaultPoint(rawValue: ProcessInfo.processInfo.environment[environmentKey] ?? "")

  /// Self-terminate if `point` is the armed fault point. Kills only `getpid()` — never another
  /// process — and is a no-op when unarmed.
  static func injectIfArmed(_ point: PersistenceFaultPoint) {
    guard armedPoint == point else { return }
    kill(getpid(), SIGKILL)
    // SIGKILL is delivered ASYNCHRONOUSLY: after `kill` returns, the calling thread can keep
    // executing until the kernel schedules termination. Under load that window intermittently let
    // the caller run the projection write and COMMIT the transaction before dying — so a
    // "rolled-back" mid-transaction crash actually committed. Suspend here forever so no later
    // statement can run: this function returns only by the process dying.
    while true { pause() }
  }
}

/// The proof-only Keychain store for the random SQLCipher database key. Follows the plan's I2 ladder:
/// (1) a data-protection keychain item in a proof access group — expected to fail with
/// `errSecMissingEntitlement` in the unsigned test host; (2) a login-keychain generic password under
/// the proof service. Key bytes never leave this store except as the returned `Data`; they are never
/// written to a retained artifact.
public enum KeychainKeyStore {
  /// Proof-only service (Task 2 precedent: `dev.commandos.proofs.lifecycle`).
  public static let proofService = "dev.commandos.proofs.persistence"

  /// Distinct proof-only access group for ladder step 1 (data-protection keychain). Kept separate
  /// from `proofService` so the two Keychain scopes are not conflated; step 1 fails closed with
  /// `errSecMissingEntitlement` in the unsigned host regardless of this value.
  public static let proofAccessGroup = "dev.commandos.proofs.persistence.keys"

  /// The SQLCipher database key is a random 32-byte value.
  public static let databaseKeyByteCount = 32

  public enum Tier: String, Sendable {
    case dataProtectionAccessGroup
    case loginKeychain
  }

  public struct Resolution: Sendable {
    public let key: Data
    public let tier: Tier
    /// Human-readable, key-free constraints recorded in evidence.
    public let constraints: [String]
  }

  public enum StoreError: Error, Equatable {
    /// The Keychain scope required user authorization; no human is available, so the proof is blocked.
    case authorizationRequired
    /// A stored item was present but malformed — for example, not the expected key length.
    case malformedItem
    case unexpectedStatus(OSStatus)
  }

  /// Resolve (create-if-absent, else load) the 32-byte proof key for `account`, recording which tier
  /// served it and the tier's constraints.
  public static func resolveProofKey(account: String) throws -> Resolution {
    var constraints: [String] = []
    let candidate = try randomKey()

    // Ladder step 1: data-protection keychain + proof access group. Expected to fail closed with
    // `errSecMissingEntitlement` in the unsigned test host; recorded, then fall through.
    var step1Add = baseAttributes(account: account, useDataProtection: true)
    step1Add[kSecAttrAccessGroup as String] = proofAccessGroup
    step1Add[kSecValueData as String] = candidate
    let step1Status = SecItemAdd(step1Add as CFDictionary, nil)
    switch step1Status {
    case errSecSuccess, errSecDuplicateItem:
      let key = try loadKey(account: account, useDataProtection: true, accessGroup: proofAccessGroup)
      return Resolution(key: key, tier: .dataProtectionAccessGroup, constraints: constraints)
    case errSecInteractionNotAllowed:
      throw StoreError.authorizationRequired
    case errSecMissingEntitlement:
      constraints.append(
        "Data-protection keychain access group unavailable in the unsigned test host "
          + "(errSecMissingEntitlement); using the login keychain.")
    default:
      constraints.append(
        "Data-protection keychain add returned OSStatus \(step1Status); using the login keychain.")
    }

    // Ladder step 2: login keychain generic password.
    constraints.append(
      "Login keychain generic password under the proof service; ThisDeviceOnly accessibility is not "
        + "enforced by the file-based login keychain.")
    var step2Add = baseAttributes(account: account, useDataProtection: false)
    step2Add[kSecValueData as String] = candidate
    let step2Status = SecItemAdd(step2Add as CFDictionary, nil)
    switch step2Status {
    case errSecSuccess, errSecDuplicateItem:
      break
    case errSecInteractionNotAllowed:
      throw StoreError.authorizationRequired
    default:
      throw StoreError.unexpectedStatus(step2Status)
    }
    let key = try loadKey(account: account, useDataProtection: false, accessGroup: nil)
    return Resolution(key: key, tier: .loginKeychain, constraints: constraints)
  }

  private static func baseAttributes(account: String, useDataProtection: Bool) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecUseDataProtectionKeychain as String: useDataProtection,
      kSecAttrService as String: proofService,
      kSecAttrAccount as String: account,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
  }

  private static func randomKey() throws -> Data {
    var key = Data(count: databaseKeyByteCount)
    let status = key.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, databaseKeyByteCount, $0.baseAddress!)
    }
    guard status == errSecSuccess else { throw StoreError.unexpectedStatus(status) }
    return key
  }

  private static func loadKey(
    account: String, useDataProtection: Bool, accessGroup: String?
  ) throws -> Data {
    var query = baseAttributes(account: account, useDataProtection: useDataProtection)
    query.removeValue(forKey: kSecAttrAccessible as String)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
    var out: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &out)
    switch status {
    case errSecSuccess:
      guard let data = out as? Data, data.count == databaseKeyByteCount else {
        throw StoreError.malformedItem
      }
      return data
    case errSecInteractionNotAllowed:
      throw StoreError.authorizationRequired
    default:
      throw StoreError.unexpectedStatus(status)
    }
  }

  /// Delete every proof-service item for `account` in both tiers. Idempotent; used in teardown.
  public static func deleteProofKey(account: String) {
    for useDataProtection in [true, false] {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain as String: useDataProtection,
        kSecAttrService as String: proofService,
        kSecAttrAccount as String: account,
      ]
      SecItemDelete(query as CFDictionary)
    }
  }

  /// Delete EVERY item under the proof service in both tiers, regardless of account. Idempotent.
  /// Run at the start of each test class (via the inherited class `setUp`) to sweep items orphaned by
  /// a crashed prior run whose per-test teardown never executed; a per-account delete cannot reach an
  /// account whose name was lost with the crash.
  public static func deleteAllProofKeys() {
    for useDataProtection in [true, false] {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain as String: useDataProtection,
        kSecAttrService as String: proofService,
      ]
      SecItemDelete(query as CFDictionary)
    }
  }
}

/// Builds the redacted, searchable projection text for one event payload. The FTS index is populated
/// only from this output, never from a raw event body — so redaction cannot be bypassed.
public struct ProjectionRedactor: Sendable {
  public let redact: @Sendable (Data) -> String
  public init(redact: @escaping @Sendable (Data) -> String) {
    self.redact = redact
  }

  /// Default: decode the payload as UTF-8 with no redaction. The persistence proof supplies a
  /// redactor that removes the seeded sentinel.
  public static let identityUTF8 = ProjectionRedactor { String(decoding: $0, as: UTF8.self) }
}

/// The seam through which the SQLCipher database key is supplied. In sub-task 3a the proof opens an
/// unencrypted database (`nil` key); sub-task 3b replaces the provider with the Keychain-backed one
/// without changing the schema or the call sites.
public struct JournalKeyProvider: Sendable {
  public let resolveKey: @Sendable () throws -> Data?
  public init(resolveKey: @escaping @Sendable () throws -> Data?) {
    self.resolveKey = resolveKey
  }

  /// Sub-task 3a stub: no key is applied. Replaced by the Keychain-backed provider in 3b.
  public static let unencryptedProofStub = JournalKeyProvider { nil }

  /// A provider that applies a fixed key resolved once (e.g. from `KeychainKeyStore`). The same key
  /// is applied to every connection the pool opens.
  public static func fixed(_ key: Data) -> JournalKeyProvider {
    JournalKeyProvider { key }
  }
}

/// An append-only, optimistic-concurrency event journal over a GRDB `DatabasePool`.
///
/// Correctness under concurrency comes from the storage layer, not from scheduler timing: every
/// append performs its head check and its inserts inside a single `write` transaction, and a
/// `DatabasePool` admits one writer at a time. Two writers racing at the same `expectedRevision`
/// are therefore serialised — the first commits and advances the head; the second observes the new
/// head and fails with a typed conflict.
public actor EncryptedJournal: ProofEventJournal {
  /// Normal read/write, or read-only recovery after a corrupt page is detected on open.
  public enum Mode: Sendable { case normal, recovery }

  /// The open-time integrity check over a keyed database: returns one entry per failing page (empty
  /// when intact) and MAY throw when integrity cannot be verified. Injectable so a test can simulate
  /// an erroring check (a real I/O error or `SQLITE_NOTADB` is impractical to force on disk); a real
  /// open always uses `cipherIntegrityCheck`.
  public typealias IntegrityCheck = @Sendable (Database) throws -> [String]

  private let dbPool: DatabasePool
  private let redactor: ProjectionRedactor
  private let mode: Mode
  /// Retained so `createBackup` can key the backup destination with the same passphrase, producing
  /// an encrypted artifact. Never exposed; the key bytes leave only as an in-memory `Data`.
  private let keyProvider: JournalKeyProvider

  /// Whether the journal opened into read-only recovery (a corrupt page was detected). Reads remain
  /// best-effort; `append` is refused.
  public var isInRecovery: Bool { mode == .recovery }

  public init(
    databaseURL: URL,
    keyProvider: JournalKeyProvider = .unencryptedProofStub,
    redactor: ProjectionRedactor = .identityUTF8,
    integrityCheck: @escaping IntegrityCheck = EncryptedJournal.cipherIntegrityCheck
  ) throws {
    self.redactor = redactor
    self.keyProvider = keyProvider
    do {
      // Resolve the key ONCE (a blocked Keychain scope surfaces here and is preserved distinctly in
      // the catch below). The same key is applied to every connection the pool opens, and whether the
      // database is keyed drives the integrity check.
      let key = try keyProvider.resolveKey()
      var configuration = Configuration()
      configuration.foreignKeysEnabled = true
      // Encryption-key seam: sub-task 3b passes a Keychain-resolved key here; 3a passes nil, so the
      // database opens unencrypted. The schema and pragmas below are final regardless of the key.
      configuration.prepareDatabase { db in
        if let key { try db.usePassphrase(key) }
      }
      let pool = try DatabasePool(path: databaseURL.path, configuration: configuration)
      // Force SQLCipher to decrypt the header now: a wrong key fails here, before any read is served.
      try pool.read { db in _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master") }

      // MUTATION POINT 3c-CORRUPTION: detect a corrupt (or unverifiable) database on open and enter
      // read-only recovery. A corrupt database must never accept an append; skipping this check
      // (always `.normal`) lets a corrupt journal acknowledge a write over unverifiable pages.
      if try Self.hasIntegrityFailure(pool, isKeyed: key != nil, check: integrityCheck) {
        self.dbPool = pool
        self.mode = .recovery
      } else {
        try JournalMigrator().makeMigrator().migrate(pool)
        self.dbPool = pool
        self.mode = .normal
      }
    } catch let error as KeychainKeyStore.StoreError where error == .authorizationRequired {
      // MUTATION POINT 3b-BLOCKED: a blocked Keychain scope (the key provider itself needs user
      // authorization) is preserved DISTINCTLY, never collapsed into `cannotOpenDatabase` — the
      // caller must be able to skip on it, not mistake it for a wrong-key open failure.
      throw error
    } catch {
      // MUTATION POINT 3b-KEY: a key that cannot open the database fails closed with a typed error;
      // it is never silently treated as an empty database.
      throw JournalError.cannotOpenDatabase
    }
  }

  public func append(
    streamID: UUID,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) async throws -> ClosedRange<UInt64> {
    // MUTATION POINT 3c-RECOVERY-GUARD: a journal in read-only recovery never acknowledges a write —
    // it fails closed with a typed error before touching the database, so a corrupt store can never
    // accept new events. Removing this guard lets a corrupt journal acknowledge an append.
    guard mode == .normal else { throw JournalError.readOnlyRecovery }
    guard !events.isEmpty else { throw JournalError.emptyEvents }
    let streamKey = streamID.uuidString
    let commandKey = commandID.uuidString
    let appendedAt = Date().ISO8601Format()
    let redactor = self.redactor

    let range = try await dbPool.write { db in
      // MUTATION POINT 2: duplicate-commandID idempotency. A replay of an already-recorded command
      // returns the original range and inserts nothing. Removing this guard re-applies the events.
      let bounds = try Row.fetchOne(
        db,
        sql: """
          SELECT MIN(revision) AS lo, MAX(revision) AS hi
          FROM event WHERE streamID = ? AND commandID = ?
          """,
        arguments: [streamKey, commandKey])
      if let bounds, let lo = bounds["lo"] as Int64?, let hi = bounds["hi"] as Int64? {
        return UInt64(lo)...UInt64(hi)
      }

      // MUTATION POINT 1: optimistic concurrency. The stream head must equal `expectedRevision`;
      // otherwise the caller lost the race and gets a typed conflict carrying the real head.
      let head =
        try Int64.fetchOne(
          db,
          sql: "SELECT COALESCE(MAX(revision), 0) FROM event WHERE streamID = ?",
          arguments: [streamKey]) ?? 0
      guard UInt64(head) == expectedRevision else {
        throw JournalError.revisionConflict(expected: expectedRevision, actual: UInt64(head))
      }

      var revision = head
      for payload in events {
        revision += 1
        let checksum = EventRecord.canonicalChecksum(
          streamID: streamID, revision: UInt64(revision), commandID: commandID, payload: payload)
        try db.execute(
          sql: """
            INSERT INTO event (streamID, revision, commandID, payload, checksum, appendedAt)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
          arguments: [streamKey, revision, commandKey, payload, checksum, appendedAt])

        // FAULT POINT between-append-and-projection: a crash here (inside the single write
        // transaction, after the event insert but before the projection write) must roll the whole
        // transaction back — neither the event nor the projection may survive. No-op unless armed.
        PersistenceFault.injectIfArmed(.betweenAppendAndProjection)

        // MUTATION POINT 3b-FTS: the searchable projection is the REDACTED text only; the raw event
        // body is never handed to the projection or its FTS index.
        // MUTATION POINT 3c-SPLIT: the projection write shares this append's SINGLE write transaction
        // with the event insert above (proving append+projection atomicity for 3c). Committing the
        // event in a separate transaction before this write breaks atomicity — a mid-append crash
        // then leaves the event without its projection.
        let projectionText = redactor.redact(payload)
        try db.execute(
          sql: "INSERT INTO projection (streamID, revision, redactedText) VALUES (?, ?, ?)",
          arguments: [streamKey, revision, projectionText])
        try db.execute(
          sql: "INSERT INTO projection_fts (redactedText, streamID, revision) VALUES (?, ?, ?)",
          arguments: [projectionText, streamKey, revision])
      }
      return UInt64(head + 1)...UInt64(revision)
    }

    // FAULT POINT after-commit-before-ack: the transaction is durably committed above; a crash here
    // — before the range is returned to the caller — models a commit the caller never saw
    // acknowledged. On reopen the events must be fully present, and a same-`commandID` retry must
    // return this same range (crash-safe exactly-once). No-op unless armed.
    PersistenceFault.injectIfArmed(.afterCommitBeforeAck)
    return range
  }

  public func read(streamID: UUID, after revision: UInt64) async throws -> [EventRecord] {
    let streamKey = streamID.uuidString
    // Stored revisions are SQLite integers (Int64); nothing can follow a revision above Int64.max.
    guard revision <= UInt64(Int64.max) else { return [] }

    return try await dbPool.read { db in
      // MUTATION POINT 3: the `after` boundary is strictly greater than `revision` (N+1 …). Using
      // `>=` would duplicate the boundary record.
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT revision, commandID, payload, checksum, appendedAt
          FROM event WHERE streamID = ? AND revision > ? ORDER BY revision
          """,
        arguments: [streamKey, Int64(revision)])

      return try rows.map { row in
        let recordRevision = UInt64(row["revision"] as Int64)
        let payload: Data = row["payload"]
        let storedChecksum: String = row["checksum"]
        let commandKey: String = row["commandID"]
        let appendedAtString: String = row["appendedAt"]
        guard let commandID = UUID(uuidString: commandKey) else {
          throw JournalError.checksumMismatch(streamID: streamID, revision: recordRevision)
        }

        // MUTATION POINT 4: recompute the canonical checksum and verify it against the stored
        // column. Skipping this returns a silently tampered row instead of failing closed.
        let recomputed = EventRecord.canonicalChecksum(
          streamID: streamID, revision: recordRevision, commandID: commandID, payload: payload)
        guard recomputed == storedChecksum else {
          throw JournalError.checksumMismatch(streamID: streamID, revision: recordRevision)
        }

        guard let appendedAt = try? Date(appendedAtString, strategy: .iso8601) else {
          throw JournalError.checksumMismatch(streamID: streamID, revision: recordRevision)
        }
        return EventRecord(
          streamID: streamID, revision: recordRevision, commandID: commandID,
          payload: payload, checksum: storedChecksum, appendedAt: appendedAt)
      }
    }
  }

  public func createBackup(at destination: URL) async throws -> BackupEnvelope {
    guard mode == .normal else { throw JournalError.readOnlyRecovery }
    let key = try keyProvider.resolveKey()

    // MUTATION POINT 3c-BACKUP-PLAINTEXT: key the backup destination with the SAME passphrase so the
    // artifact is encrypted at rest. Backing up through an unencrypted connection writes the events
    // in plaintext — the seeded sentinel would then appear in the backup bytes.
    var destinationConfiguration = Configuration()
    destinationConfiguration.prepareDatabase { db in
      if let key { try db.usePassphrase(key) }
    }
    let destinationPool: DatabasePool
    do {
      destinationPool = try DatabasePool(
        path: destination.path, configuration: destinationConfiguration)
      // MUTATION POINT 3c-BACKUP-COPY: copy every page of the source into the keyed destination.
      // Skipping the copy leaves an empty artifact — a restore then reproduces none of the source's
      // stream digests, counts, or FTS results.
      try dbPool.backup(to: destinationPool)
    } catch {
      // Preserve the underlying failure rather than discarding it.
      throw JournalError.backupFailed(String(describing: error))
    }

    // Fingerprint the ARTIFACT, not the live source. Reading every envelope field from the
    // destination pool — inside one read snapshot — makes "the envelope describes the backup" true by
    // construction: no interleaved append on the live journal can make them diverge (Q-I1).
    let migrator = JournalMigrator().makeMigrator()
    return try await destinationPool.read { db in
      BackupEnvelope(
        schemaVersion: try migrator.appliedMigrations(db).count,
        perStreamHashes: try Self.computeStreamDigests(db),
        recordCounts: try Self.computeRecordCounts(db),
        createdAt: Date())
    }
  }

  /// Per-stream rolling hash over each record's stored checksum in revision order — the integrity
  /// fingerprint the backup envelope records and a restored journal must reproduce exactly. Keyed by
  /// `streamID.uuidString`. No payload or key material is exposed.
  public func streamDigests() async throws -> [String: String] {
    try await dbPool.read { db in try Self.computeStreamDigests(db) }
  }

  /// Record count per stream, keyed by `streamID.uuidString`.
  public func recordCounts() async throws -> [String: Int] {
    try await dbPool.read { db in try Self.computeRecordCounts(db) }
  }

  private static func computeStreamDigests(_ db: Database) throws -> [String: String] {
    let rows = try Row.fetchAll(
      db, sql: "SELECT streamID, checksum FROM event ORDER BY streamID, revision")
    var checksumsByStream: [String: [String]] = [:]
    for row in rows {
      let streamID: String = row["streamID"]
      let checksum: String = row["checksum"]
      checksumsByStream[streamID, default: []].append(checksum)
    }
    return checksumsByStream.mapValues { BackupEnvelope.rollingHash(over: $0) }
  }

  private static func computeRecordCounts(_ db: Database) throws -> [String: Int] {
    let rows = try Row.fetchAll(
      db, sql: "SELECT streamID, COUNT(*) AS n FROM event GROUP BY streamID")
    var counts: [String: Int] = [:]
    for row in rows { counts[row["streamID"]] = Int(row["n"] as Int64) }
    return counts
  }

  /// Whether the open database has a corrupt page. For a KEYED database this runs SQLCipher's
  /// page-HMAC check (`cipher_integrity_check`), which reports one row per failing page and does not
  /// abort on a page failure; any ERROR it does raise (an I/O failure, an unreadable/truncated file,
  /// a mode that cannot be verified) is PROPAGATED — the journal must never open `.normal` over a
  /// database whose integrity could not be checked. A KEYLESS database (sub-task 3a plaintext) has no
  /// ciphertext to corrupt and no page HMACs, so the pragma does not apply and it is intact by
  /// construction; this is decided structurally by `isKeyed`, never by swallowing a thrown error.
  private static func hasIntegrityFailure(
    _ pool: DatabasePool, isKeyed: Bool, check: IntegrityCheck
  ) throws -> Bool {
    guard isKeyed else { return false }
    return try pool.read { db in
      let issues = try check(db)
      return issues.contains { $0.lowercased() != "ok" }
    }
  }

  /// SQLCipher's page-HMAC check: one row per failing page, empty when intact. Any error it raises is
  /// propagated by the caller — never swallowed — so an unverifiable database cannot open `.normal`.
  /// The default `integrityCheck`; public only so it can serve as the initializer's default value.
  public static func cipherIntegrityCheck(_ db: Database) throws -> [String] {
    try String.fetchAll(db, sql: "PRAGMA cipher_integrity_check")
  }

  /// The migration identifiers recorded as applied in this database, in application order.
  public func appliedMigrationIdentifiers() async throws -> [String] {
    let migrator = JournalMigrator().makeMigrator()
    return try await dbPool.read { db in
      try migrator.appliedMigrations(db)
    }
  }

  /// Distinct stream IDs whose redacted projection matches the FTS5 query, in a stable order. Search
  /// runs only against the redacted projection column — never the raw event body.
  public func search(_ query: String) async throws -> [UUID] {
    try await dbPool.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT DISTINCT streamID FROM projection_fts
          WHERE projection_fts MATCH ? ORDER BY streamID
          """,
        arguments: [query])
      return rows.compactMap { UUID(uuidString: $0["streamID"]) }
    }
  }
}
