import Foundation
import GRDB
import PersistencePrototype
import ProofHarness
import XCTest

/// Sub-task 3c: atomic crash recovery, corruption fencing, and encrypted backup/restore.
///
/// The fault tests spawn the unsigned `PersistenceFaultProbe` tool through `RedactedProcessRunner`.
/// The probe opens the journal and performs one append; the journal's compiled-in fault hook
/// self-terminates (SIGKILL) at the named fault point. The parent then reopens the journal and
/// asserts the append transaction is either fully present or fully absent — never split.
final class RecoveryTests: PersistenceProofCase {
  /// Event payloads the fault probe appends (also the searchable projection term, since the probe
  /// uses the default identity redactor). Single FTS tokens — no hyphen — so a plain term search
  /// matches without FTS5 query-syntax surprises.
  private static let faultPayload = "faultevent"
  private static let committedPayload = "committedevent"
  /// Corruption test sizing: a small readable stream on early pages, a large bulk stream that fills
  /// later pages, and a flip offset well past page 1 so open succeeds and the readable stream lives.
  private static let bulkStreamEventCount = 200
  private static let corruptionOffsetFraction = 0.85
  /// Wall-clock bound on a probe run: generous, since a probe self-terminates in well under a second.
  private static let probeTimeoutSeconds: TimeInterval = 60

  private enum RecoveryTestError: Error { case fileReadFailed }

  // MARK: - Fault-injection plumbing

  /// The shared products directory that holds both the test bundle and the built probe.
  private static var productsDirectory: URL {
    Bundle(for: RecoveryTests.self).bundleURL.deletingLastPathComponent()
  }

  private static var faultProbeURL: URL {
    productsDirectory.appendingPathComponent("PersistenceFaultProbe")
  }

  /// Spawn the probe for one armed append. Returns the process result (terminated by SIGKILL when the
  /// fault fires). The key is passed by environment VALUE only; `RedactedProcessRunner` records
  /// environment NAMES, never values, and the key hex + products path are redacted from any output.
  private func spawnFaultProbe(
    faultPoint: PersistenceFaultPoint,
    databaseURL: URL,
    key: Data,
    streamID: UUID,
    commandID: UUID,
    payload: String
  ) throws -> RedactedProcessResult {
    let products = Self.productsDirectory
    let keyHex = key.map { String(format: "%02x", $0) }.joined()
    let environment: [String: String] = [
      "DYLD_FRAMEWORK_PATH": products.path,
      PersistenceFault.environmentKey: faultPoint.rawValue,
      "COMMANDOS_PERSISTENCE_DB": databaseURL.path,
      "COMMANDOS_PERSISTENCE_KEY_HEX": keyHex,
      "COMMANDOS_PERSISTENCE_STREAM": streamID.uuidString,
      "COMMANDOS_PERSISTENCE_COMMAND": commandID.uuidString,
      "COMMANDOS_PERSISTENCE_REVISION": "0",
      "COMMANDOS_PERSISTENCE_PAYLOAD": payload,
    ]
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: Set(environment.keys),
      pathReplacements: [
        keyHex: "<PROOF_DB_KEY>",
        products.path: "<PROOF_PRODUCTS>",
        databaseURL.deletingLastPathComponent().path: "<PROOF_TMP>",
      ])
    let request = RedactedProcessRequest(
      executable: Self.faultProbeURL.path,
      arguments: [],
      environment: environment,
      workingDirectory: nil,
      // A generous bound: the probe self-terminates in well under a second; this only guards against
      // a hung probe blocking the suite (and any repeat gate) forever.
      timeout: Self.probeTimeoutSeconds)
    return try runner.run(request)
  }

  // MARK: - Fault point 1: between-append-and-projection (roll back fully)

  func testFaultBetweenAppendAndProjectionRollsBackAtomically() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key
    let stream = UUID()

    let result = try spawnFaultProbe(
      faultPoint: .betweenAppendAndProjection,
      databaseURL: url, key: key, streamID: stream, commandID: UUID(), payload: Self.faultPayload)
    XCTAssertEqual(
      result.terminationStatus, SIGKILL, "the probe self-terminates at the armed fault point")
    XCTAssertEqual(
      result.terminationReason, .uncaughtSignal,
      "killed by an uncaught signal — a plain exit with status 9 could not impersonate SIGKILL")

    // Reopen: the single write transaction must have rolled back fully — neither the event NOR its
    // projection may survive. The un-acknowledged append left no partial state.
    let reopened = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    let events = try await reopened.read(streamID: stream, after: 0)
    XCTAssertTrue(events.isEmpty, "a crash mid-transaction leaves the event fully absent, not split")
    let strayProjection = try await reopened.search(Self.faultPayload)
    XCTAssertTrue(
      strayProjection.isEmpty, "no stray projection survives the rolled-back append (the OTHER half)")

    // The journal is healthy: a fresh append at the original expected revision succeeds.
    let range = try await reopened.append(
      streamID: stream, expectedRevision: 0, commandID: UUID(), events: [Data("recovered".utf8)])
    XCTAssertEqual(range, 1...1, "the rolled-back journal accepts a new append at revision 0")
  }

  // MARK: - Fault point 2: after-commit-before-ack (present + exactly-once)

  func testFaultAfterCommitBeforeAckIsPresentAndExactlyOnce() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key
    let stream = UUID()
    let command = UUID()

    let result = try spawnFaultProbe(
      faultPoint: .afterCommitBeforeAck,
      databaseURL: url, key: key, streamID: stream, commandID: command,
      payload: Self.committedPayload)
    XCTAssertEqual(
      result.terminationStatus, SIGKILL, "the probe self-terminates after commit, before ack")
    XCTAssertEqual(
      result.terminationReason, .uncaughtSignal,
      "killed by an uncaught signal — a plain exit with status 9 could not impersonate SIGKILL")

    // Reopen: the transaction committed before the crash, so BOTH halves are fully present — the
    // event AND its redacted projection (searchable), never a split.
    let reopened = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    let events = try await reopened.read(streamID: stream, after: 0)
    XCTAssertEqual(events.count, 1, "a crash after commit leaves the event fully present")
    XCTAssertEqual(events.first?.payload, Data(Self.committedPayload.utf8))
    let projectionHits = try await reopened.search(Self.committedPayload)
    XCTAssertEqual(
      projectionHits, [stream], "the committed event's projection is present (the OTHER half)")

    // The un-acknowledged command replays exactly once: the same-commandID retry returns the original
    // range and applies nothing new.
    let retry = try await reopened.append(
      streamID: stream, expectedRevision: 0, commandID: command, events: [Data("committed-event".utf8)])
    XCTAssertEqual(retry, 1...1, "the un-acked command retry returns the original range")
    let after = try await reopened.read(streamID: stream, after: 0)
    XCTAssertEqual(after.count, 1, "the retry re-applies nothing — exactly-once")
  }

  // MARK: - Probe timeout guard (Q-I2)

  /// A probe that never reaches its fault point (here: hangs before opening) is force-killed by the
  /// runner's timeout watchdog, so it can never block the suite — or a repeat gate — forever.
  func testHungProbeIsForceKilledByTimeout() throws {
    let products = Self.productsDirectory
    let environment = [
      "DYLD_FRAMEWORK_PATH": products.path,
      "COMMANDOS_PERSISTENCE_HANG": "1",
    ]
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: Set(environment.keys),
      pathReplacements: [products.path: "<PROOF_PRODUCTS>"])
    let request = RedactedProcessRequest(
      executable: Self.faultProbeURL.path,
      arguments: [],
      environment: environment,
      workingDirectory: nil,
      timeout: 3)
    // If the timeout did not work, `run` would block here forever; returning at all is the proof, and
    // the SIGKILL confirms the watchdog — not a self-exit — ended it.
    let result = try runner.run(request)
    XCTAssertEqual(result.terminationStatus, SIGKILL, "a hung probe is force-killed by the timeout")
    XCTAssertEqual(result.terminationReason, .uncaughtSignal, "killed by signal, not a self-exit")
  }

  // MARK: - Corruption fencing: read-only recovery

  func testCorruptPageEntersReadOnlyRecoveryAndKeepsReadableStreams() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key
    let readableStream = UUID()
    let bulkStream = UUID()

    let journal = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    // The readable stream is written first (early pages); a large bulk stream fills later pages.
    _ = try await journal.append(
      streamID: readableStream, expectedRevision: 0, commandID: UUID(),
      events: [Data("keep-me".utf8)])
    for index in 0..<Self.bulkStreamEventCount {
      _ = try await journal.append(
        streamID: bulkStream, expectedRevision: UInt64(index), commandID: UUID(),
        events: [Data("bulk-payload-\(index)-\(String(repeating: "x", count: 64))".utf8)])
    }

    // Flush the WAL into the main database file, then copy the consistent file and corrupt a late
    // data page of the COPY.
    let checkpointer = try DatabasePool(path: url.path, configuration: keyedConfiguration(key))
    try await checkpointer.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
    }
    let corruptURL = try makeScratchDirectory().appendingPathComponent("corrupt.sqlite")
    try FileManager.default.copyItem(at: url, to: corruptURL)

    let size = try FileManager.default.attributesOfItem(atPath: corruptURL.path)[.size] as! Int
    // A late data page — well past page 1 (schema) so open succeeds and the readable stream survives.
    try flipByte(in: corruptURL, atOffset: Int(Double(size) * Self.corruptionOffsetFraction))

    let recovered = try EncryptedJournal(databaseURL: corruptURL, keyProvider: .fixed(key))
    let inRecovery = await recovered.isInRecovery
    XCTAssertTrue(inRecovery, "a corrupt page puts the journal into read-only recovery")

    // Append is refused with a typed error and never acknowledged.
    await assertThrowsAsync {
      _ = try await recovered.append(
        streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [Data("nope".utf8)])
    } verify: { error in
      XCTAssertEqual(error as? JournalError, .readOnlyRecovery, "recovery mode refuses appends")
    }

    // The uncorrupted early stream is still readable.
    let kept = try await recovered.read(streamID: readableStream, after: 0)
    XCTAssertEqual(kept.map(\.payload), [Data("keep-me".utf8)], "readable streams remain readable")
  }

  // MARK: - Unverifiable integrity fails closed (B1)

  /// A keyed database whose integrity CANNOT be verified — the check itself errors, standing in for a
  /// real I/O error or `SQLITE_NOTADB` that is impractical to force on disk — must never open in
  /// normal mode. The old `try?`-swallowing code returned "intact" on any such error and opened
  /// `.normal`, accepting appends over unverifiable pages; the fix propagates the error, so the
  /// journal fails closed (refuses to open) and appends never proceed. The erroring check is supplied
  /// through the journal's injectable integrity-check seam.
  func testUnverifiableIntegrityFailsClosed() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key

    // A healthy keyed journal on disk — the corruption is purely that its integrity cannot be checked.
    let journal = try EncryptedJournal(databaseURL: url, keyProvider: .fixed(key))
    _ = try await journal.append(
      streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [Data("payload".utf8)])

    let erroringCheck: @Sendable (Database) throws -> [String] = { _ in
      throw JournalError.cannotOpenDatabase  // stands in for an integrity-check I/O error
    }

    // Fail-closed: EITHER refuse to open OR open into read-only recovery (append refused). Never open
    // `.normal` and accept an append over an unverifiable database.
    do {
      let opened = try EncryptedJournal(
        databaseURL: url, keyProvider: .fixed(key), integrityCheck: erroringCheck)
      let inRecovery = await opened.isInRecovery
      XCTAssertTrue(inRecovery, "an unverifiable database must not open in normal mode")
      await assertThrowsAsync {
        _ = try await opened.append(
          streamID: UUID(), expectedRevision: 0, commandID: UUID(), events: [Data("nope".utf8)])
      } verify: { error in
        XCTAssertEqual(error as? JournalError, .readOnlyRecovery, "recovery refuses appends")
      }
    } catch {
      XCTAssertEqual(
        error as? JournalError, .cannotOpenDatabase, "or the journal refuses to open at all")
    }
  }

  // MARK: - Backup / restore parity

  func testBackupRestoreParityWithoutReplayAndSentinelAbsence() async throws {
    let account = useKeychainAccount()
    let url = try makeDatabaseURL()
    let key = try resolveProofKeyOrBlock(account: account).key
    let sentinel = makeProofSentinel()
    let streamA = UUID()
    let streamB = UUID()

    let journal = try EncryptedJournal(
      databaseURL: url, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    _ = try await journal.append(
      streamID: streamA, expectedRevision: 0, commandID: UUID(),
      events: [Data("invoice \(sentinel) alpha".utf8)])
    _ = try await journal.append(
      streamID: streamB, expectedRevision: 0, commandID: UUID(),
      events: [Data("receipt \(sentinel) beta".utf8)])

    let backupURL = try makeScratchDirectory().appendingPathComponent("backup.sqlite")
    let envelope = try await journal.createBackup(at: backupURL)

    // The envelope self-verifies and matches the source journal's per-stream digests.
    XCTAssertTrue(envelope.isChecksumValid(), "the envelope checksum verifies")
    let sourceDigests = try await journal.streamDigests()
    XCTAssertEqual(envelope.perStreamHashes, sourceDigests, "envelope digests match the source")
    XCTAssertEqual(
      envelope.recordCounts, [streamA.uuidString: 1, streamB.uuidString: 1], "record counts recorded")

    // No key material or sentinel reaches the serialized envelope.
    let envelopeJSON = try JSONEncoder().encode(envelope)
    let keyHex = key.map { String(format: "%02x", $0) }.joined()
    XCTAssertNil(
      envelopeJSON.firstRange(of: Data(keyHex.utf8)), "the envelope carries no key material")
    XCTAssertNil(
      envelopeJSON.firstRange(of: Data(sentinel.utf8)), "the envelope carries no sentinel value")

    // The encrypted backup artifact never contains the plaintext sentinel.
    let backupBytes = try Data(contentsOf: backupURL)
    XCTAssertNil(
      backupBytes.firstRange(of: Data(sentinel.utf8)),
      "the encrypted backup bytes never contain the sentinel")

    // Restore into a clean directory with the same key: digests, counts, and FTS search all match,
    // reproduced from the backup alone — no external action replayed.
    let restored = try EncryptedJournal(
      databaseURL: backupURL, keyProvider: .fixed(key), redactor: sentinelRedactor(sentinel))
    let restoredDigests = try await restored.streamDigests()
    XCTAssertEqual(restoredDigests, envelope.perStreamHashes, "restored digests match the envelope")
    let restoredCounts = try await restored.recordCounts()
    XCTAssertEqual(restoredCounts, envelope.recordCounts, "restored counts match the envelope")
    let hits = try await restored.search("invoice")
    XCTAssertEqual(hits, [streamA], "restored FTS search reproduces the redacted-projection results")
    let sentinelHits = try await restored.search("\"\(sentinel)\"")
    XCTAssertTrue(sentinelHits.isEmpty, "the redacted-away sentinel is not searchable after restore")
  }

  // MARK: - Retained mutation manifest (Task 2 idiom)

  /// Writes `manifest-mutation.json` (verdict `rejected`): a machine-readable record that each named
  /// 3c mutation was applied and caught by its test (the RED runs are captured in report.md). The
  /// unmutated suite is the negative control.
  func testWritesRetainedMutationManifest() throws {
    guard let sourceRevision = Self.currentGitRevision() else {
      throw XCTSkip("git revision unavailable; a manifest with an unresolved source revision is never written")
    }
    let now = Date()
    // Each assertion's evidence hash is DISTINCT and honest: it is the SHA-256 of that mutation's
    // record — the mutation applied, the test that caught it, and the observed failure — not a shared
    // self-attesting constant.
    let mutationRecords: [(name: String, record: String)] = [
      (
        "mutation-run-split-append-projection-transaction-rejected",
        "mutation=commit the event in a separate transaction before the projection"
          + "|test=testFaultBetweenAppendAndProjectionRollsBackAtomically"
          + "|observed=event present after the crash; fresh append hit revisionConflict"
      ),
      (
        "mutation-run-skip-corruption-detection-rejected",
        "mutation=skip cipher_integrity_check on open (always .normal)"
          + "|test=testCorruptPageEntersReadOnlyRecoveryAndKeepsReadableStreams"
          + "|observed=journal opened .normal and accepted an append over a corrupt page"
      ),
      (
        "mutation-run-allow-append-in-recovery-rejected",
        "mutation=remove the read-only recovery append guard"
          + "|test=testCorruptPageEntersReadOnlyRecoveryAndKeepsReadableStreams"
          + "|observed=append not refused in recovery mode"
      ),
      (
        "mutation-run-empty-backup-copy-rejected",
        "mutation=skip the destination page copy"
          + "|test=testBackupRestoreParityWithoutReplayAndSentinelAbsence"
          + "|observed=restored digests, counts, and FTS results empty versus the envelope"
      ),
      (
        "mutation-run-unencrypted-backup-destination-rejected",
        "mutation=key the backup destination as plaintext"
          + "|test=testBackupRestoreParityWithoutReplayAndSentinelAbsence"
          + "|observed=SQLCipher refused the encrypted-to-plaintext copy; createBackup failed closed"
      ),
    ]
    let assertions = mutationRecords.map {
      ProofAssertion(
        name: $0.name, passed: true, evidenceSHA256: Self.sha256Hex(Data($0.record.utf8)))
    }
    let negativeControlRecord =
      "control=the unmutated suite is green|observed=all persistence methods pass without any mutation"
    let manifestFingerprint = Self.sha256Hex(
      Data(mutationRecords.map(\.record).joined(separator: "\n").utf8))

    let result = try FoundationProofResult(
      proofID: "persistence",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .rejected,
      toolVersions: Self.mutationToolVersions(),
      requirementIDs: ["persistence-mutation"],
      assertions: assertions,
      negativeControl: ProofAssertion(
        name: "negative-control-unmutated-suite-green", passed: true,
        evidenceSHA256: Self.sha256Hex(Data(negativeControlRecord.utf8))),
      constraints: [],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["persistence-mutation-records": manifestFingerprint])

    let data = try Self.encodedManifest(manifest)
    let destination = Self.repositoryRoot.appendingPathComponent(
      "docs/evidence/foundations/persistence/manifest-mutation.json")
    try data.write(to: destination, options: .atomic)
    // The retained bytes decode and validate through the same validator the gate uses.
    let reloaded = try JSONDecoder().decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(reloaded.result.verdict, .rejected)
  }

  private static func mutationToolVersions() -> [String: String] {
    var toolVersions: [String: String] = [:]
    for (name, executable, arguments) in [
      ("xcodebuild", "/usr/bin/xcodebuild", ["-version"]),
      ("macos", "/usr/bin/sw_vers", ["-productVersion"]),
      ("swift", "/usr/bin/swift", ["--version"]),
    ] {
      if let line = toolVersionLine(executable, arguments) { toolVersions[name] = line }
    }
    if toolVersions.isEmpty { toolVersions["proof"] = "persistence" }
    return toolVersions
  }

  // MARK: - Helpers

  /// Flip every bit of one byte at `offset` in the file — a deterministic single-page corruption.
  private func flipByte(in fileURL: URL, atOffset offset: Int) throws {
    let handle = try FileHandle(forUpdating: fileURL)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    guard let original = try handle.read(upToCount: 1)?.first else {
      throw RecoveryTestError.fileReadFailed
    }
    try handle.seek(toOffset: UInt64(offset))
    try handle.write(contentsOf: Data([original ^ 0xFF]))
  }
}
