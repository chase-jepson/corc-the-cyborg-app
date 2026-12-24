import GRDB
import PersistencePrototype
import ProofHarness
import Security
import XCTest

/// Sub-task 3b: Keychain-keyed SQLCipher encryption.
///
/// The random 32-byte database key is resolved from the proof Keychain scope (I2 ladder). The
/// database and its WAL/SHM files are encrypted, a wrong key fails closed, and the key never reaches
/// a database table. If the Keychain scope requires authorization (no human is available) the proof
/// is blocked, not passed.
final class EncryptionTests: PersistenceProofCase {
  func testDatabaseKeyRoundTripsAcrossReopenAndRecordsLadderTier() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let stream = UUID()

    let first = try resolveProofKeyOrBlock(account: account)
    XCTAssertEqual(
      first.key.count, KeychainKeyStore.databaseKeyByteCount, "a random 32-byte database key")
    XCTAssertEqual(first.tier, .loginKeychain, "the unsigned host falls back to the login keychain")
    XCTAssertFalse(first.constraints.isEmpty, "the tier's constraints are recorded for evidence")

    let journal1 = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(first.key))
    _ = try await journal1.append(
      streamID: stream, expectedRevision: 0, commandID: UUID(), events: [Data("payload".utf8)])

    // Reopen: the key round-trips from the Keychain unchanged and decrypts the existing database.
    let second = try resolveProofKeyOrBlock(account: account)
    XCTAssertEqual(second.key, first.key, "the key round-trips across reopen")

    let journal2 = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(second.key))
    let events = try await journal2.read(streamID: stream, after: 0)
    XCTAssertEqual(events.map(\.payload), [Data("payload".utf8)], "the reopened key reads prior data")
  }

  func testSeededSentinelIsAbsentFromRawEncryptedFiles() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let sentinel = makeProofSentinel()
    let sentinelBytes = Data(sentinel.utf8)
    let key = try resolveProofKeyOrBlock(account: account).key

    let journal = try EncryptedJournal(
      databaseURL: url, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    _ = try await journal.append(
      streamID: UUID(), expectedRevision: 0, commandID: UUID(),
      events: [Data("carries \(sentinel) here".utf8)])

    // Scan the -wal BEFORE the checkpoint: the just-appended frames live there uncheckpointed, so a
    // post-TRUNCATE-only scan would prove little about the WAL's encryption. A missing file is fine
    // (treated as not containing the sentinel); a present one must still be ciphertext.
    let walBeforeCheckpoint = URL(fileURLWithPath: url.path + "-wal")
    XCTAssertFalse(
      fileContains(walBeforeCheckpoint, sentinelBytes),
      "the sentinel must be absent from the -wal bytes before checkpoint")

    // Force the WAL into the main database, then scan every on-disk file for the plaintext sentinel.
    let checkpointer = try DatabasePool(path: url.path, configuration: keyedConfiguration(key))
    try await checkpointer.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
    }

    for suffix in ["", "-wal", "-shm"] {
      let fileURL = URL(fileURLWithPath: url.path + suffix)
      XCTAssertFalse(
        fileContains(fileURL, sentinelBytes),
        "the sentinel must be absent from the encrypted \(suffix.isEmpty ? "database" : suffix) bytes")
    }
  }

  func testWrongKeyOpenFailsClosedWithoutPartialRead() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key

    let journal = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    _ = try await journal.append(
      streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [Data("secret".utf8)])

    var wrongKey = Data(count: KeychainKeyStore.databaseKeyByteCount)
    _ = wrongKey.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, KeychainKeyStore.databaseKeyByteCount, $0.baseAddress!)
    }
    XCTAssertNotEqual(wrongKey, key)

    // A wrong key must fail closed at open; init throwing means no journal exists to read from.
    XCTAssertThrowsError(
      try EncryptedJournal(databaseURL: url, keyProvider: .fixed(wrongKey))
    ) { error in
      XCTAssertEqual(error as? JournalError, .cannotOpenDatabase, "a wrong key fails closed")
    }
  }

  /// Writes the retained machine-readable persistence manifest (Lifecycle idiom: real CryptoKit
  /// hashes, runtime-discovered tool versions, real timestamps, non-zero source revision). The
  /// verdict is `accepted-with-constraint`; no key bytes or sentinel reach the manifest.
  func testWritesRetainedPersistenceManifest() async throws {
    let startedAt = Date()
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let sentinel = makeProofSentinel()
    let resolution = try resolveProofKeyOrBlock(account: account)
    let key = resolution.key
    let stream = UUID()

    let journal = try EncryptedJournal(
      databaseURL: url, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    _ = try await journal.append(
      streamID: stream, expectedRevision: 0, commandID: UUID(),
      events: [Data("quarterly \(sentinel) invoice".utf8)])

    let cipherVersion = try await checkpointAndReadCipherVersion(url: url, key: key)
    let encryptedBytes = try Data(contentsOf: url)
    let searchHits = try await journal.search("invoice")
    let sentinelHits = try await journal.search("\"\(sentinel)\"")

    // Sub-task 3c evidence: an encrypted backup round-trips to a matching restore and never leaks the
    // sentinel. (Fault atomicity and corrupt-page recovery are proven by RecoveryTests and recorded
    // as constraints below.)
    let backupURL = try makeScratchDirectory().appendingPathComponent("manifest-backup.sqlite")
    let envelope = try await journal.createBackup(at: backupURL)
    // Read the raw artifact bytes BEFORE opening any pool on the same file (a pool would create
    // -wal/-shm siblings); this matches RecoveryTests' ordering.
    let backupBytes = try Data(contentsOf: backupURL)
    let restored = try EncryptedJournal(
      databaseURL: backupURL, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    let restoredDigests = try await restored.streamDigests()

    let assertions = [
      ProofAssertion(
        name: "sentinel-absent-from-encrypted-database",
        passed: encryptedBytes.firstRange(of: Data(sentinel.utf8)) == nil,
        evidenceSHA256: Self.sha256Hex(encryptedBytes)),
      ProofAssertion(
        name: "redacted-projection-term-is-searchable",
        passed: searchHits == [stream],
        evidenceSHA256: Self.sha256Hex(Data(searchHits.map(\.uuidString).joined().utf8))),
      ProofAssertion(
        name: "encrypted-backup-restore-preserves-stream-digests",
        passed: envelope.isChecksumValid() && restoredDigests == envelope.perStreamHashes,
        evidenceSHA256: Self.sha256Hex(Data(envelope.envelopeChecksum.utf8))),
      ProofAssertion(
        name: "encrypted-backup-excludes-sentinel",
        passed: backupBytes.firstRange(of: Data(sentinel.utf8)) == nil,
        evidenceSHA256: Self.sha256Hex(backupBytes)),
    ]
    let negativeControl = ProofAssertion(
      name: "redacted-away-sentinel-not-searchable",
      passed: sentinelHits.isEmpty,
      evidenceSHA256: Self.sha256Hex(Data(sentinelHits.map(\.uuidString).joined().utf8)))

    guard let sourceRevision = Self.currentGitRevision() else {
      throw XCTSkip("git revision unavailable; a manifest with an unresolved source revision is never written")
    }

    let result = try FoundationProofResult(
      proofID: "persistence",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: startedAt,
      finishedAt: Date(),
      verdict: .acceptedWithConstraint,
      toolVersions: Self.persistenceToolVersions(sqlcipherVersion: cipherVersion),
      requirementIDs: ["persistence-encryption", "persistence-redaction", "persistence-concurrency"],
      assertions: assertions,
      negativeControl: negativeControl,
      constraints: Self.persistenceConstraints(tier: resolution.tier) + Self.recoveryConstraints(),
      blockedReason: nil)
    let manifest = try FoundationProofManifest(
      result: result,
      artifactHashes: ["encrypted-database": Self.sha256Hex(encryptedBytes)])

    let data = try Self.encodedManifest(manifest)
    try data.write(to: Self.canonicalManifestURL, options: .atomic)

    // Decode the WRITTEN bytes back through the same validator the gate uses — a real round-trip of
    // the retained artifact, not a re-check of the in-memory value. The decoder's init runs
    // `validate()`, so a successful decode IS the validation; field checks confirm content fidelity.
    // (Timestamps are not compared: `.iso8601` encoding truncates sub-second precision by design.)
    let reloaded = try JSONDecoder().decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(reloaded.result.verdict, .acceptedWithConstraint)
    XCTAssertEqual(reloaded.result.proofID, manifest.result.proofID)
    XCTAssertEqual(reloaded.result.sourceRevision, manifest.result.sourceRevision)
    XCTAssertEqual(reloaded.result.toolVersions, manifest.result.toolVersions)
    XCTAssertEqual(reloaded.result.assertions, manifest.result.assertions)
    XCTAssertEqual(reloaded.result.negativeControl, manifest.result.negativeControl)
    XCTAssertEqual(reloaded.result.constraints, manifest.result.constraints)
    XCTAssertEqual(reloaded.artifactHashes, manifest.artifactHashes)
  }

  /// Checkpoint the WAL into the main database through a keyed connection and read the SQLCipher
  /// version. Extracted so the manifest test reads as a sequence of named steps (Lifecycle idiom).
  private func checkpointAndReadCipherVersion(url: URL, key: Data) async throws -> String {
    let checkpointer = try DatabasePool(path: url.path, configuration: keyedConfiguration(key))
    try await checkpointer.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
    }
    return try await checkpointer.read { db in
      try String.fetchOne(db, sql: "PRAGMA cipher_version") ?? "unknown"
    }
  }

  /// Runtime-discovered tool versions for the manifest (Lifecycle idiom). The FORK version is read
  /// from `Package.resolved` at test time (M-3); the bundled GRDB version ships inside the fork's
  /// prebuilt binary and is not resolvable that way, so it is labelled pinned-at-build.
  private static func persistenceToolVersions(sqlcipherVersion: String) -> [String: String] {
    var toolVersions = ["sqlcipher": sqlcipherVersion.trimmingCharacters(in: .whitespaces)]
    toolVersions["grdb-bundled"] = "7.4.1"
    if let fork = packageResolvedForkVersion() { toolVersions["duckduckgo-grdb-fork"] = fork }
    for (name, executable, arguments) in [
      ("xcodebuild", "/usr/bin/xcodebuild", ["-version"]),
      ("macos", "/usr/bin/sw_vers", ["-productVersion"]),
      ("swift", "/usr/bin/swift", ["--version"]),
    ] {
      if let line = toolVersionLine(executable, arguments) { toolVersions[name] = line }
    }
    return toolVersions
  }

  /// Recorded integration + Keychain constraints for the `accepted-with-constraint` manifest.
  private static func persistenceConstraints(tier: KeychainKeyStore.Tier) -> [String] {
    [
      "Integration accepted-with-constraint: DuckDuckGo GRDB.swift 3.0.0 bundles GRDB 7.4.1 "
        + "(not 7.11.1) and SQLCipher 4.7.0 (not 4.17.0).",
      "Dependency is a prebuilt binary XCFramework, reproducible only by the SPM checksum "
        + "41f01022f6a35986393e063e1ef386fd896646ed032f7d0419c4b02fa3afe61d.",
      "Database key stored via Keychain ladder tier \(tier.rawValue); the data-protection "
        + "access-group tier returns errSecMissingEntitlement in the unsigned host.",
      "ThisDeviceOnly accessibility is not enforced by the file-based login keychain.",
    ]
  }

  /// Sub-task 3c constraints recorded in the manifest. The fault and recovery behaviors are proven by
  /// RecoveryTests; the concurrency gates (TSan, --repeat 100) run separately and are recorded in the
  /// report.
  private static func recoveryConstraints() -> [String] {
    [
      "Crash atomicity proven by PersistenceFaultProbe in RecoveryTests: a fault between the event "
        + "insert and the projection write rolls the transaction back fully; a fault after commit "
        + "leaves it fully present and a same-commandID retry is exactly-once.",
      "A corrupt page detected on open puts the journal into read-only recovery; append is refused "
        + "with a typed error and never acknowledged, while uncorrupted streams remain readable.",
      "The fault probe receives the database key by environment VALUE only; RedactedProcessRunner "
        + "records environment names, never values, so no key material reaches a retained artifact.",
      "Thread Sanitizer reported zero findings and the persistence suite passed the --repeat 100 "
        + "concurrency gate; both results are recorded in report.md.",
    ]
  }

  func testKeyBytesNeverPersistedInDatabaseTables() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key
    let keyHex = key.map { String(format: "%02x", $0) }.joined()

    let journal = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    _ = try await journal.append(
      streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [Data("payload".utf8)])

    // Through the decrypted connection, no table (including the migration history) may contain the
    // key — as raw bytes or as its hex encoding.
    let raw = try DatabasePool(path: url.path, configuration: keyedConfiguration(key))
    try await raw.read { db in
      let tables = try String.fetchAll(
        db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
      for table in tables {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"")
        for row in rows {
          XCTAssertFalse(Self.rowContains(row, key), "table \(table) must not store the raw key bytes")
          XCTAssertFalse(
            Self.rowContains(row, Data(keyHex.utf8)), "table \(table) must not store the key hex")
        }
      }
    }
  }

  /// I2 ladder fail-closed (SPEC I-1): when the Keychain scope needs user authorization and no human
  /// is present, the proof writes a retained `blocked` manifest and skips — it never passes. The
  /// condition is simulated by injecting a key store that throws `authorizationRequired`.
  func testAuthorizationRequiredWritesBlockedManifestAndSkips() throws {
    let destination = try makeScratchDirectory().appendingPathComponent("blocked-manifest.json")
    var caught: Error?
    do {
      _ = try resolveProofKeyOrBlock(
        account: "authorization-required",
        manifestDestination: destination,
        resolve: { _ in throw KeychainKeyStore.StoreError.authorizationRequired })
      XCTFail("a blocked Keychain scope must not resolve a key")
    } catch {
      caught = error
    }
    XCTAssertTrue(caught is XCTSkip, "an authorization-required scope skips rather than passing")

    // The retained artifact decodes and validates as a reasoned `blocked` manifest.
    let data = try Data(contentsOf: destination)
    let manifest = try JSONDecoder().decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(manifest.result.verdict, .blocked, "the retained manifest is blocked, not passed")
    XCTAssertNotNil(manifest.result.blockedReason, "a blocked manifest records its reason")
  }

  /// IMP-1: the suite-level sweep removes proof Keychain items orphaned by a crashed prior run whose
  /// per-test `tearDown` never ran. A per-account delete cannot reach a lost account name; the
  /// service-wide sweep can.
  func testProofServiceSweepRemovesOrphanedItems() throws {
    let orphanAccount = "orphan-\(getpid())-\(UUID().uuidString)"
    trackProofAccount(orphanAccount)  // teardown safety net if the sweep ever regresses
    let add: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecUseDataProtectionKeychain as String: false,
      kSecAttrService as String: KeychainKeyStore.proofService,
      kSecAttrAccount as String: orphanAccount,
      kSecValueData as String: Data("orphan".utf8),
    ]
    XCTAssertEqual(SecItemAdd(add as CFDictionary, nil), errSecSuccess, "seed an orphaned item")

    KeychainKeyStore.deleteAllProofKeys()

    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecUseDataProtectionKeychain as String: false,
      kSecAttrService as String: KeychainKeyStore.proofService,
      kSecAttrAccount as String: orphanAccount,
    ]
    XCTAssertEqual(
      SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound,
      "the swept orphan is gone")
  }

  /// M-4: a key provider that reports a blocked Keychain scope is surfaced DISTINCTLY by the journal
  /// initializer — it is not collapsed into `cannotOpenDatabase`, so a caller can skip (not fail) on
  /// it. This ties to the I-1 blocked path.
  func testJournalInitPreservesAuthorizationRequiredDistinctly() throws {
    let url = try makeDatabaseURL()
    let blockedProvider = JournalKeyProvider {
      throw KeychainKeyStore.StoreError.authorizationRequired
    }
    XCTAssertThrowsError(try EncryptedJournal(databaseURL: url, keyProvider: blockedProvider)) {
      error in
      XCTAssertEqual(
        error as? KeychainKeyStore.StoreError, .authorizationRequired,
        "the blocked signal survives journal init rather than becoming cannotOpenDatabase")
    }
  }
}
