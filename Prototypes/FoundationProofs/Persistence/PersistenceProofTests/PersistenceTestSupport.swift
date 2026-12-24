import CryptoKit
import Foundation
import GRDB
import PersistencePrototype
import ProofHarness
import XCTest

/// Shared base for the persistence proof test cases. Owns idempotent teardown (temporary directories
/// outside the repository and proof Keychain items), scratch-directory / database-URL helpers, the
/// async throwing assertion, the runtime-assembled proof sentinel, and the blocked-scope path.
///
/// Crash resilience is provided by a class-level sweep, not per account: the inherited `setUp`
/// (class) sweeps every item under the proof Keychain service once before EACH test class runs
/// (four classes per run — strictly more sweeping than once per run), so items orphaned by a
/// crashed prior run — whose per-test `tearDown` never executed and whose account names were lost
/// with the crash — cannot survive into this run. Per-account deletion in `tearDown` is the normal
/// clean-run path. The persistence scheme runs non-parallel, so the sweep never races a live key.
class PersistenceProofCase: XCTestCase {
  private var scratchDirectories: [URL] = []
  private var keychainAccounts: [String] = []

  override class func setUp() {
    super.setUp()
    KeychainKeyStore.deleteAllProofKeys()
  }

  override func tearDown() {
    for directory in scratchDirectories {
      try? FileManager.default.removeItem(at: directory)
    }
    scratchDirectories = []
    for account in keychainAccounts {
      KeychainKeyStore.deleteProofKey(account: account)
    }
    keychainAccounts = []
    super.tearDown()
  }

  func makeScratchDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "commandos-persistence-\(getpid())-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    scratchDirectories.append(directory)
    return directory
  }

  func makeDatabaseURL() throws -> URL {
    try makeScratchDirectory().appendingPathComponent("journal.sqlite")
  }

  /// A fresh proof Keychain account (unique per call) scheduled for `tearDown` deletion. The
  /// per-call UUID makes a collision with an existing item impossible, so no pre-delete is needed;
  /// crash orphans are handled once by the suite-level `setUp` sweep, not here.
  func useKeychainAccount() -> String {
    let account = "proof-key-\(getpid())-\(UUID().uuidString)"
    keychainAccounts.append(account)
    return account
  }

  /// Register `account` for `tearDown` deletion without allocating a new one — used by a test that
  /// adds a proof Keychain item directly and still wants clean teardown.
  func trackProofAccount(_ account: String) {
    keychainAccounts.append(account)
  }

  /// A distinctive marker seeded into event payloads. Assembled at runtime from fragments so the
  /// whole literal never appears verbatim in any tracked or retained file (evidence names it
  /// `<PROOF_SENTINEL>`). The assembled value is deliberately a FixtureGuard-REJECTED account
  /// identifier (`acct_` + digits): if a retained report ever echoed it, `FixtureGuard` and
  /// `sanitize-proof-report.sh` fail closed on it, so the negative-control backstop is real — not a
  /// benign string that would slip through a leak.
  func makeProofSentinel() -> String {
    ["acct", "_", "Zeph", "yrine", "4", "2", "Quo", "kka"].joined()
  }

  /// A GRDB configuration that applies `key` to every connection — used by tests that open a second
  /// raw connection (checkpoint, shadow-table dump) to the encrypted database.
  func keyedConfiguration(_ key: Data) -> Configuration {
    var configuration = Configuration()
    configuration.foreignKeysEnabled = true
    configuration.prepareDatabase { db in try db.usePassphrase(key) }
    return configuration
  }

  /// A redactor that removes `sentinel` from the projection text.
  func sentinelRedactor(_ sentinel: String) -> ProjectionRedactor {
    ProjectionRedactor { data in
      String(decoding: data, as: UTF8.self).replacingOccurrences(of: sentinel, with: "<REDACTED>")
    }
  }

  /// Whether a file's raw bytes contain `needle`. Missing files are treated as not containing it.
  func fileContains(_ url: URL, _ needle: Data) -> Bool {
    guard let bytes = try? Data(contentsOf: url) else { return false }
    return bytes.firstRange(of: needle) != nil
  }

  /// Whether any string/blob column of a row contains `needle`. Static so it can be used inside a
  /// GRDB `@Sendable` read closure without capturing the (non-Sendable) test case.
  static func rowContains(_ row: Row, _ needle: Data) -> Bool {
    for (_, value) in row {
      switch value.storage {
      case .string(let string):
        if Data(string.utf8).firstRange(of: needle) != nil { return true }
      case .blob(let blob):
        if blob.firstRange(of: needle) != nil { return true }
      default:
        break
      }
    }
    return false
  }

  static func attempt<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await operation()) } catch { return .failure(error) }
  }

  // MARK: - Blocked-scope path (I2 ladder fail-closed)

  /// The canonical retained persistence manifest path.
  static var canonicalManifestURL: URL {
    repositoryRoot.appendingPathComponent("docs/evidence/foundations/persistence/manifest.json")
  }

  /// Resolve the proof key, or — if the Keychain scope requires user authorization and no human is
  /// present — write a retained `blocked` manifest and `XCTSkip`. A blocked scope is NEVER passed.
  /// `resolve` is injectable so a test can simulate the authorization-required condition; a real run
  /// leaves it defaulted to `KeychainKeyStore.resolveProofKey`.
  @discardableResult
  func resolveProofKeyOrBlock(
    account: String,
    manifestDestination: URL? = nil,
    resolve: (String) throws -> KeychainKeyStore.Resolution = KeychainKeyStore.resolveProofKey,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> KeychainKeyStore.Resolution {
    do {
      return try resolve(account)
    } catch KeychainKeyStore.StoreError.authorizationRequired {
      let reason =
        "Proof Keychain scope required user authorization; no human is available in the automated "
        + "run, so the persistence proof is blocked rather than passed."
      try Self.writeBlockedManifest(
        reason: reason, to: manifestDestination ?? Self.canonicalManifestURL)
      throw XCTSkip(reason, file: file, line: line)
    }
  }

  /// Build and write a valid `blocked` persistence manifest (Lifecycle idiom: real hashes, runtime
  /// tool versions, real timestamps, non-zero source revision, no key material). Used only when the
  /// Keychain scope is unavailable; a real run reaches the `accepted-with-constraint` writer instead.
  static func writeBlockedManifest(reason: String, to destination: URL) throws {
    guard let sourceRevision = currentGitRevision() else {
      // A manifest with an unresolved source revision is never written; the skip still fires.
      return
    }
    let evidence = sha256Hex(Data(reason.utf8))
    let assertion = ProofAssertion(
      name: "keychain-scope-required-authorization", passed: true, evidenceSHA256: evidence)
    let negativeControl = ProofAssertion(
      name: "no-key-material-in-blocked-manifest", passed: true, evidenceSHA256: evidence)
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "persistence",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .blocked,
      toolVersions: blockedToolVersions(),
      requirementIDs: ["persistence-encryption"],
      assertions: [assertion],
      negativeControl: negativeControl,
      constraints: [
        "Proof Keychain scope (dev.commandos.proofs.persistence) required user authorization; "
          + "no human is available in the automated run."
      ],
      blockedReason: reason)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["blocked-scope-reason": evidence])
    try encodedManifest(manifest).write(to: destination, options: .atomic)
  }

  /// Minimal non-empty tool versions for a blocked manifest (validation requires at least one).
  static func blockedToolVersions() -> [String: String] {
    var toolVersions: [String: String] = [:]
    if let line = toolVersionLine("/usr/bin/sw_vers", ["-productVersion"]) {
      toolVersions["macos"] = line
    }
    if toolVersions.isEmpty { toolVersions["proof"] = "persistence" }
    return toolVersions
  }

  // MARK: - Evidence helpers (Lifecycle idiom)

  /// Canonical manifest encoding: sorted keys, pretty-printed, ISO-8601 dates, trailing newline.
  static func encodedManifest(_ manifest: FoundationProofManifest) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    return data
  }

  /// The DuckDuckGo GRDB fork version pinned in `Package.resolved`, read at test time (M-3), or nil
  /// if it cannot be located. The bundled GRDB version is not resolvable this way (the fork ships a
  /// prebuilt binary), so it stays labelled pinned-at-build in the manifest and report.
  static func packageResolvedForkVersion() -> String? {
    let url = repositoryRoot.appendingPathComponent(
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace"
        + "/xcshareddata/swiftpm/Package.resolved")
    guard let data = try? Data(contentsOf: url),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let pins = json["pins"] as? [[String: Any]]
    else { return nil }
    for pin in pins {
      let location = (pin["location"] as? String ?? "").lowercased()
      guard location.contains("duckduckgo") else { continue }
      if let state = pin["state"] as? [String: Any], let version = state["version"] as? String {
        return version
      }
    }
    return nil
  }

  /// Repository root, from this file's path (…/Persistence/PersistenceProofTests/<file>.swift).
  static var repositoryRoot: URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }

  static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// First line of a tool's output, trimmed — canonical text for `toolVersions` (no newlines).
  static func toolVersionLine(_ executable: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let first = String(decoding: data, as: UTF8.self)
      .split(separator: "\n").first.map(String.init) ?? ""
    let trimmed = first.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// The current git revision (40-char lowercase), or nil if it cannot be resolved — a manifest with
  /// an unresolved source revision is never written.
  static func currentGitRevision() -> String? {
    guard let line = toolVersionLine("/usr/bin/git", ["-C", repositoryRoot.path, "rev-parse", "HEAD"])
    else { return nil }
    let isHex = line.count == 40 && line.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    return isHex ? line : nil
  }

  func assertThrowsAsync(
    _ operation: () async throws -> Void,
    verify: (Error) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) async {
    do {
      try await operation()
      XCTFail("expected an error to be thrown", file: file, line: line)
    } catch {
      verify(error)
    }
  }
}
