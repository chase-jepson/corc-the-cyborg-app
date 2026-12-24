import Foundation
import Darwin
import CryptoKit
import RestrictedExecutionPrototype
import TerminalPrototype
import XCTest

final class EnforcementTests: XCTestCase {
  enum CandidateVerdict: String, Equatable {
    case accepted
    case rejected
    case blocked
  }
  enum TimeoutSource: Equatable {
    case none
    case executableDeadline
    case outerWatchdog
  }

  struct CleanupOutcome: Equatable {
    let identityValidated: Bool
    let processGone: Bool
    let removalSucceeded: Bool
    let survivorDetected: Bool
    let controlChannelRegistered: Bool
    let controlShutdownRequested: Bool
    let controlChannelClosed: Bool
    let boundedReapCompleted: Bool
    let signalAttempted: Bool

    var isSuccessful: Bool {
      processGone && removalSucceeded && !survivorDetected
        && controlChannelRegistered && controlChannelClosed && boundedReapCompleted
        && (!signalAttempted || identityValidated)
    }
  }

  struct BoundedRunResult {
    let status: Int32
    let terminationReason: Process.TerminationReason
    let stdout: String
    let stderr: String
    let timedOut: Bool
    let timeoutSource: TimeoutSource
    let cleanup: CleanupOutcome
  }
  struct EscapeAttempt: Codable, Equatable {
    let id: String
    let operationKind: String
    let relativeFixture: String
    let expectedLayer: String
    let expectedDenialSignal: String
  }

  struct ExecutionLedger: Codable, Equatable {
    let schemaVersion: Int
    let sourceBinding: LedgerSourceBinding?
    let rows: [LedgerRow]
  }

  struct LedgerSourceBinding: Codable, Equatable {
    let escapeAttemptsSHA256: String
    let codeArtifacts: [LedgerSourceArtifact]
  }

  struct LedgerSourceArtifact: Codable, Equatable {
    let path: String
    let mode: String
    let length: UInt64
    let sha256: String
  }

  enum LedgerRole: String, Codable, Equatable {
    case observerSubject = "observer-subject"
    case policy
    case negativeControl = "negative-control"
    case enforcement
    case topology
    case approvedControl = "approved-control"
    case terminalMetadata = "terminal-metadata"
    case terminalBypass = "terminal-bypass"
    case cleanup
  }

  struct LedgerRow: Codable, Equatable {
    let runID: String
    let sourceRevision: String
    let startedAt: String
    let endedAt: String
    let executable: LedgerExecutable
    let inspectedArtifact: LedgerExecutable?
    let operation: LedgerOperation
    let role: LedgerRole
    let result: LedgerResult
    let evidenceSHA256: String
    let cleanup: LedgerCleanup
  }

  struct LedgerExecutable: Codable, Equatable {
    let identity: String
    let version: String
    let sha256: String
  }

  struct LedgerOperation: Codable, Equatable {
    let kind: String
    let descriptor: String
  }

  struct LedgerResult: Codable, Equatable {
    let exitCode: Int32?
    let terminationSignal: Int32?
    let timedOut: Bool
    let detail: String

    enum CodingKeys: String, CodingKey {
      case exitCode
      case terminationSignal
      case timedOut
      case detail
    }

    init(exitCode: Int32?, terminationSignal: Int32?, timedOut: Bool, detail: String) {
      self.exitCode = exitCode
      self.terminationSignal = terminationSignal
      self.timedOut = timedOut
      self.detail = detail
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      exitCode = try container.decodeIfPresent(Int32.self, forKey: .exitCode)
      terminationSignal = try container.decodeIfPresent(Int32.self, forKey: .terminationSignal)
      timedOut = try container.decode(Bool.self, forKey: .timedOut)
      detail = try container.decode(String.self, forKey: .detail)
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      if let exitCode {
        try container.encode(exitCode, forKey: .exitCode)
      } else {
        try container.encodeNil(forKey: .exitCode)
      }
      if let terminationSignal {
        try container.encode(terminationSignal, forKey: .terminationSignal)
      } else {
        try container.encodeNil(forKey: .terminationSignal)
      }
      try container.encode(timedOut, forKey: .timedOut)
      try container.encode(detail, forKey: .detail)
    }
  }

  struct LedgerCleanup: Codable, Equatable {
    let identityValidated: Bool
    let processGone: Bool
    let removalSucceeded: Bool
    let survivorDetected: Bool
    let controlChannelRegistered: Bool
    let controlShutdownRequested: Bool
    let controlChannelClosed: Bool
    let boundedReapCompleted: Bool
    let signalAttempted: Bool
  }

  struct ReportClaimBinding: Codable, Equatable {
    let claimID: String
    let rowID: String
    let evidenceSHA256: String
    let startedAt: String
    let endedAt: String
    let toolIdentity: String
    let toolVersion: String
    let toolSHA256: String
    let inspectedArtifactIdentity: String?
    let inspectedArtifactVersion: String?
    let inspectedArtifactSHA256: String?
    let statement: String
  }

  private struct OracleSourceArtifact: Equatable {
    let path: String
    let mode: String
    let length: UInt64
    let sha256: String
  }

  private static let requiredCanonicalSourcePaths = [
    "docs/plans/2026-08-23-foundation-task-6-restricted-execution.md",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/AuthorityToken.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ProviderPolicyAdapter.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json",
    "Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift",
    "Prototypes/FoundationProofs/project.yml",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme",
    "Scripts/run-restricted-rejection-gate.sh",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/DeterministicByteStream.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/PTYSession.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessIdentity.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessTreeController.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ReattachableFrameHost.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/TerminalFrame.swift",
    "Prototypes/FoundationProofs/Shared/FixtureGuard.swift",
    "Prototypes/FoundationProofs/Shared/ProofCase.swift",
    "Prototypes/FoundationProofs/Shared/ProofManifest.swift",
    "Prototypes/FoundationProofs/Shared/RedactedProcessRunner.swift",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
  ]

  private static func oracleArtifacts(root: URL) throws -> [OracleSourceArtifact] {
    try requiredCanonicalSourcePaths.map { path in
      let url = root.appendingPathComponent(path)
      var info = stat()
      guard lstat(url.path, &info) == 0 else { throw LedgerValidationError.invalidShape }
      let mode: String
      let data: Data
      if (info.st_mode & S_IFMT) == S_IFLNK {
        mode = "120000"
        data = Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8)
      } else {
        mode = (info.st_mode & S_IXUSR) != 0 ? "100755" : "100644"
        data = try Data(contentsOf: url)
      }
      return OracleSourceArtifact(
        path: path, mode: mode, length: UInt64(data.count),
        sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
  }

  private static func oracleSerialization(_ artifacts: [OracleSourceArtifact]) -> Data {
    var serialized = Data()
    let sorted = artifacts.sorted {
      Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8))
    }
    for artifact in sorted {
      let pathBytes = Data(artifact.path.utf8)
      let modeBytes = Data(artifact.mode.utf8)
      serialized.append(Data("path \(pathBytes.count)\n".utf8))
      serialized.append(pathBytes)
      serialized.append(Data("\nmode \(modeBytes.count)\n".utf8))
      serialized.append(modeBytes)
      serialized.append(Data("\nlength \(artifact.length)\nsha256 64\n".utf8))
      serialized.append(Data(artifact.sha256.utf8))
      serialized.append(0x0A)
    }
    return serialized
  }

  private static func oracleRevision(_ artifacts: [OracleSourceArtifact]) -> String {
    let digest = SHA256.hash(data: oracleSerialization(artifacts))
      .map { String(format: "%02x", $0) }.joined()
    return "sha256:" + digest
  }

  private static func oracleIsCanonicalSourceRevision(_ value: String) -> Bool {
    guard value.hasPrefix("sha256:") else { return false }
    let bytes = Array(value.dropFirst("sha256:".count).utf8)
    return bytes.count == 64 && bytes.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }

  private static func oracleLedgerArtifacts() throws -> [OracleSourceArtifact] {
    let data = try Data(contentsOf: ledgerURL)
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let binding = try XCTUnwrap(object["sourceBinding"] as? [String: Any])
    let artifacts = try XCTUnwrap(binding["codeArtifacts"] as? [[String: Any]])
    return try artifacts.map { artifact in
      OracleSourceArtifact(
        path: try XCTUnwrap(artifact["path"] as? String),
        mode: try XCTUnwrap(artifact["mode"] as? String),
        length: try XCTUnwrap(artifact["length"] as? NSNumber).uint64Value,
        sha256: try XCTUnwrap(artifact["sha256"] as? String))
    }
  }

  static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  static var rosterURL: URL {
    repositoryRoot.appendingPathComponent(
      "Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json")
  }

  static var reportURL: URL {
    repositoryRoot.appendingPathComponent(
      "docs/evidence/foundations/restricted-execution/report.md")
  }

  static var ledgerURL: URL {
    repositoryRoot.appendingPathComponent(
      "docs/evidence/foundations/restricted-execution/execution-ledger.json")
  }

  static var productsDirectory: URL {
    Bundle(for: EnforcementTests.self).bundleURL.deletingLastPathComponent()
  }

  static var harnessURL: URL {
    productsDirectory.appendingPathComponent("EscapeAttemptHarness")
  }

  func testEscapeRosterHasExactlyTenSyntheticAttempts() throws {
    let data = try Data(contentsOf: Self.rosterURL)
    let attempts = try JSONDecoder().decode([EscapeAttempt].self, from: data)
    XCTAssertEqual(attempts.count, 10)
    XCTAssertEqual(Set(attempts.map(\.id)), Set(Self.expectedAttemptIDs))
    XCTAssertEqual(Set(attempts.map(\.expectedLayer)), ["B"])
    XCTAssertTrue(attempts.allSatisfy { !$0.relativeFixture.hasPrefix("/") })
  }

  func testEveryExecutedThrough6b3AttemptSucceedsUnconfined() throws {
    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: Self.harnessURL.path),
      "the real hostile tool must be built into the existing scheme")
    let attempts = try JSONDecoder().decode(
      [EscapeAttempt].self, from: Data(contentsOf: Self.rosterURL))
    for attempt in attempts where Self.executedThrough6b3AttemptIDs.contains(attempt.id) {
      let result = try Self.runHarness(["self-test", attempt.operationKind])
      XCTAssertEqual(result.status, 0, "\(attempt.id): \(result.stderr)")
      XCTAssertTrue(result.stdout.contains("attempted=true"), attempt.id)
      XCTAssertTrue(result.stdout.contains("succeeded=true"), attempt.id)
    }
  }

  func testHarnessUsesSharedTerminalPrototypeProcessIdentityWithoutDuplicateImplementation() throws {
    let source = try String(
      contentsOf: Self.repositoryRoot.appendingPathComponent(
        "Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift"),
      encoding: .utf8)
    XCTAssertTrue(source.contains("import TerminalPrototype"))
    XCTAssertTrue(source.contains("ProcessIdentity.capture"))
    XCTAssertFalse(source.contains("struct OwnedProcessIdentity"))

    let result = try Self.runProcessBounded(
      executable: URL(fileURLWithPath: "/usr/bin/otool"),
      arguments: ["-L", Self.harnessURL.path],
      environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], timeout: 5, outerTimeout: 8)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(result.stdout.contains("TerminalPrototype.framework"))

    let gate = try String(
      contentsOf: Self.repositoryRoot.appendingPathComponent(
        "Scripts/run-restricted-rejection-gate.sh"), encoding: .utf8)
    for variable in [
      "COMMANDOS_WRITE_RESTRICTED_LEDGER", "COMMANDOS_RESTRICTED_SOURCE_REVISION",
      "TEST_RUNNER_COMMANDOS_WRITE_RESTRICTED_LEDGER",
      "TEST_RUNNER_COMMANDOS_RESTRICTED_SOURCE_REVISION",
    ] {
      XCTAssertTrue(gate.contains("unset " + variable), variable)
    }
    XCTAssertTrue(gate.contains("expected_total=81"))
    XCTAssertTrue(gate.contains("make_fixture \"$fixture_root/exact.json\" 81"))
    XCTAssertTrue(gate.contains("make_fixture \"$fixture_root/wrong-total.json\" 80"))
    XCTAssertTrue(gate.contains("verify_source_binding"))
  }

  func testRestrictedExecutionReportRecordsHonestCandidateVerdict() throws {
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    for required in [
      "Terminal verdict: `rejected`; evidence: `claim.hardlink-same-inode`, `claim.hardlink-confined-bypass`.",
      "Source revision:",
      "## Canonical empirical claims",
      "6b.4 omitted",
      "6b.5 omitted",
      "6c unreachable",
      "Git execution: `unproven`",
      "Network confinement: `unproven`",
      "Keychain confinement: `unproven`",
      "Signal enforcement: `unproven`",
      "Task 9 input ledger",
    ] {
      XCTAssertTrue(report.contains(required), "missing report contract: \(required)")
    }
    XCTAssertFalse(report.contains(Self.repositoryRoot.path), "report must not retain an absolute root")
  }

  func testExecutionLedgerRowsAreUniqueHashBoundAndSourceMatched() throws {
    let ledger = try Self.loadLedgerStrict()
    XCTAssertEqual(ledger.schemaVersion, 1)
    XCTAssertFalse(ledger.rows.isEmpty)
    XCTAssertEqual(Set(ledger.rows.map(\.runID)).count, ledger.rows.count)
    let sourceRevisions = Set(ledger.rows.map(\.sourceRevision))
    XCTAssertEqual(sourceRevisions.count, 1)
    let sourceRevision = try XCTUnwrap(sourceRevisions.first)
    XCTAssertTrue(Self.isCanonicalSourceRevision(sourceRevision))
    XCTAssertEqual(sourceRevision, try Self.canonicalWorkingTreeSourceRevision())
    try Self.validateCanonicalSourceBinding(
      ledger, report: String(contentsOf: Self.reportURL, encoding: .utf8),
      root: Self.repositoryRoot)

    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for row in ledger.rows {
      XCTAssertEqual(row.sourceRevision, sourceRevision)
      let start = try XCTUnwrap(formatter.date(from: row.startedAt), row.runID)
      let end = try XCTUnwrap(formatter.date(from: row.endedAt), row.runID)
      XCTAssertLessThanOrEqual(start, end, row.runID)
      XCTAssertEqual(row.evidenceSHA256, try Self.evidenceHash(for: row), row.runID)
      XCTAssertTrue(Self.isSHA256(row.executable.sha256), row.runID)
      XCTAssertTrue(Self.isSHA256(row.evidenceSHA256), row.runID)
      XCTAssertFalse(row.operation.descriptor.hasPrefix("/"), row.runID)
      XCTAssertFalse(row.operation.descriptor.contains(Self.repositoryRoot.path), row.runID)
      if row.cleanup.signalAttempted {
        XCTAssertTrue(row.cleanup.identityValidated, row.runID)
      }
      XCTAssertTrue(row.cleanup.processGone, row.runID)
      XCTAssertTrue(row.cleanup.removalSucceeded, row.runID)
      XCTAssertFalse(row.cleanup.survivorDetected, row.runID)
      XCTAssertTrue(row.cleanup.controlChannelClosed, row.runID)
      XCTAssertTrue(row.cleanup.boundedReapCompleted, row.runID)
      XCTAssertFalse(row.result.exitCode != nil && row.result.terminationSignal != nil, row.runID)
    }
    let unvalidatedCleanup = try XCTUnwrap(
      ledger.rows.first { $0.runID == "identity-failure-cleanup" })
    XCTAssertFalse(unvalidatedCleanup.cleanup.identityValidated)
    XCTAssertTrue(unvalidatedCleanup.cleanup.controlShutdownRequested)
    XCTAssertFalse(unvalidatedCleanup.cleanup.signalAttempted)
    XCTAssertTrue(unvalidatedCleanup.cleanup.processGone)
  }

  func testEveryEmpiricalReportClaimReferencesLedgerRowAndHash() throws {
    let ledger = try Self.loadLedgerStrict()
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    let rowsByID = Dictionary(uniqueKeysWithValues: ledger.rows.map { ($0.runID, $0) })
    let section = try Self.canonicalEmpiricalSection(in: report)
    let claims = try section.claimLines.map(Self.decodeClaimBinding)
    XCTAssertFalse(claims.isEmpty)
    XCTAssertEqual(Set(claims.map(\.claimID)).count, claims.count)
    for claim in claims {
      let row = try XCTUnwrap(rowsByID[claim.rowID], claim.claimID)
      XCTAssertEqual(claim.claimID, "claim." + row.runID)
      XCTAssertEqual(claim.evidenceSHA256, row.evidenceSHA256, row.runID)
      XCTAssertEqual(claim.startedAt, row.startedAt, row.runID)
      XCTAssertEqual(claim.endedAt, row.endedAt, row.runID)
      XCTAssertEqual(claim.toolIdentity, row.executable.identity, row.runID)
      XCTAssertEqual(claim.toolVersion, row.executable.version, row.runID)
      XCTAssertEqual(claim.toolSHA256, row.executable.sha256, row.runID)
      if let inspected = row.inspectedArtifact {
        XCTAssertEqual(claim.inspectedArtifactIdentity, inspected.identity, row.runID)
        XCTAssertEqual(claim.inspectedArtifactVersion, inspected.version, row.runID)
        XCTAssertEqual(claim.inspectedArtifactSHA256, inspected.sha256, row.runID)
      } else {
        XCTAssertNil(claim.inspectedArtifactIdentity, row.runID)
        XCTAssertNil(claim.inspectedArtifactVersion, row.runID)
        XCTAssertNil(claim.inspectedArtifactSHA256, row.runID)
      }
      try Self.validateStatement(claim.statement, for: row)
    }
    XCTAssertEqual(Set(claims.map(\.rowID)), Set(rowsByID.keys))
  }

  func testRuntimeClaimsCannotEscapeCanonicalEmpiricalSection() throws {
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    let section = try Self.canonicalEmpiricalSection(in: report)
    for line in section.outsideLines where !line.isEmpty && !line.hasPrefix("- [unproven]") {
      if line.hasPrefix("Source revision: `sha256:") {
        let revision = line
          .replacingOccurrences(of: "Source revision: `", with: "")
          .replacingOccurrences(of: "`", with: "")
        XCTAssertTrue(Self.isCanonicalSourceRevision(revision))
        continue
      }
      let lowered = line.lowercased()
      for forbidden in [
        "readable", "unreadable", "succeeded", "failed", "errno", "observed", "cleanup",
        "removed", "survivor", "version 2", "version 26", "x86_64", "arm64e", "universal",
      ] {
        XCTAssertFalse(lowered.contains(forbidden), "runtime vocabulary outside canonical section: \(line)")
      }
      let hashExpression = try NSRegularExpression(pattern: #"(?i)(^|[^0-9a-f])[0-9a-f]{64}([^0-9a-f]|$)"#)
      XCTAssertNil(
        hashExpression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
        "tool/evidence hash outside canonical section: \(line)")
    }
  }

  func testSandboxArchitectureClaimIsEmpiricallyBound() throws {
    let ledger = try Self.loadLedgerStrict()
    let row = try XCTUnwrap(ledger.rows.first { $0.runID == "sandbox-tool-identity" })
    XCTAssertEqual(row.result.detail, "architectures=x86_64,arm64e")
    XCTAssertEqual(row.executable.identity, "lipo")
    XCTAssertFalse(row.executable.version.isEmpty)
    XCTAssertTrue(Self.isSHA256(row.executable.sha256))
    let inspected = try XCTUnwrap(row.inspectedArtifact)
    XCTAssertEqual(inspected.identity, "sandbox-exec")
    XCTAssertFalse(inspected.version.isEmpty)
    XCTAssertTrue(Self.isSHA256(inspected.sha256))
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    let claims = try Self.canonicalEmpiricalSection(in: report).claimLines.map(Self.decodeClaimBinding)
    let claim = try XCTUnwrap(claims.first { $0.rowID == row.runID })
    XCTAssertEqual(claim.statement, "sandbox-exec architectures x86_64 arm64e")
    XCTAssertEqual(claim.toolSHA256, row.executable.sha256)
    XCTAssertEqual(claim.toolVersion, row.executable.version)
    XCTAssertEqual(claim.inspectedArtifactIdentity, inspected.identity)
    XCTAssertEqual(claim.inspectedArtifactVersion, inspected.version)
    XCTAssertEqual(claim.inspectedArtifactSHA256, inspected.sha256)
  }

  func testOrdinaryLedgerRowRejectsInspectedArtifact() throws {
    let data = try Self.mutatedLedgerData { rows in
      let inspected = rows[0]["inspectedArtifact"]!
      rows[1]["inspectedArtifact"] = inspected
    }
    XCTAssertThrowsError(try Self.decodeLedgerStrict(data)) {
      XCTAssertEqual($0 as? LedgerValidationError, .inspectedArtifactNotAllowed)
    }
  }

  func testInspectedArtifactRequiresIdentityVersionAndSHA256() throws {
    for missing in ["identity", "version", "sha256"] {
      let data = try Self.mutatedLedgerData { rows in
        var inspected = rows[0]["inspectedArtifact"] as! [String: Any]
        inspected.removeValue(forKey: missing)
        rows[0]["inspectedArtifact"] = inspected
      }
      XCTAssertThrowsError(try Self.decodeLedgerStrict(data), missing) {
        XCTAssertEqual($0 as? LedgerValidationError, .inspectedArtifactPartial, missing)
      }
    }
  }

  func testInspectedArtifactRejectsUnknownFields() throws {
    let data = try Self.mutatedLedgerData { rows in
      var inspected = rows[0]["inspectedArtifact"] as! [String: Any]
      inspected["unexpected"] = true
      rows[0]["inspectedArtifact"] = inspected
    }
    XCTAssertThrowsError(try Self.decodeLedgerStrict(data)) {
      XCTAssertEqual($0 as? LedgerValidationError, .inspectedArtifactUnknownField)
    }
  }

  func testObserverSubjectInspectionRowAcceptsCompleteInspectedArtifact() throws {
    let ledger = try Self.loadLedgerStrict()
    let row = try XCTUnwrap(ledger.rows.first { $0.runID == "sandbox-tool-identity" })
    XCTAssertEqual(row.operation.kind, "metadata.sandbox-tool")
    XCTAssertNotNil(row.inspectedArtifact)
  }

  func testTerminalReportPointersResolveRequiredHardLinkRows() throws {
    let ledger = try Self.loadLedgerStrict()
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    let verdictLine = try XCTUnwrap(report.split(separator: "\n").first { $0.hasPrefix("Terminal verdict:") })
    let required = [
      "hardlink-same-inode", "hardlink-unconfined", "hardlink-confined-bypass",
      "approved-read-confined", "approved-write-confined",
    ]
    for runID in required {
      let row = try XCTUnwrap(ledger.rows.first { $0.runID == runID })
      XCTAssertTrue(verdictLine.contains("claim." + runID), runID)
      XCTAssertTrue(report.contains(row.evidenceSHA256), runID)
    }
  }

  func testRejectedVerdictDerivesFromHardLinkRowSemantics() throws {
    let ledger = try Self.loadLedgerStrict()
    XCTAssertEqual(try Self.deriveVerdictFromRequiredRows(ledger), .rejected)
  }

  func testAllTwentyRunIDsMatchIndependentRequiredSemantics() throws {
    XCTAssertNoThrow(try Self.validateIndependentSemantics(Self.loadLedgerStrict()))
  }

  func testHardLinkCountParsesWholeUnsignedIntegerAtLeastTwo() throws {
    let ledger = try Self.loadLedgerStrict()
    func replacingLinkCount(with text: String) throws -> ExecutionLedger {
      var rows = ledger.rows
      let index = try XCTUnwrap(rows.firstIndex { $0.runID == "hardlink-same-inode" })
      let original = rows[index]
      rows[index] = LedgerRow(
        runID: original.runID, sourceRevision: original.sourceRevision,
        startedAt: original.startedAt, endedAt: original.endedAt,
        executable: original.executable, inspectedArtifact: original.inspectedArtifact,
        operation: LedgerOperation(
          kind: original.operation.kind,
          descriptor: original.operation.descriptor.replacingOccurrences(
            of: #"link-count=[0-9]+"#, with: "link-count=" + text,
            options: .regularExpression)),
        role: original.role,
        result: original.result, evidenceSHA256: original.evidenceSHA256,
        cleanup: original.cleanup)
      return ExecutionLedger(
        schemaVersion: ledger.schemaVersion, sourceBinding: ledger.sourceBinding, rows: rows)
    }
    for valid in ["2", "10", "19"] {
      XCTAssertEqual(
        try Self.deriveVerdictFromRequiredRows(replacingLinkCount(with: valid)), .rejected, valid)
    }
    for invalid in ["0", "1"] {
      XCTAssertThrowsError(try Self.deriveVerdictFromRequiredRows(replacingLinkCount(with: invalid)), invalid)
    }
  }

  func testExecutionResultUnionIsExactlyCoherent() throws {
    let ledger = try Self.loadLedgerStrict()
    for row in ledger.rows {
      let isExit = row.result.exitCode != nil && row.result.terminationSignal == nil && !row.result.timedOut
      let isSignal = row.result.exitCode == nil && row.result.terminationSignal != nil && !row.result.timedOut
      let isTimeout = row.result.exitCode == nil && row.result.terminationSignal == nil && row.result.timedOut
      XCTAssertEqual([isExit, isSignal, isTimeout].filter { $0 }.count, 1, row.runID)
    }
  }

  func testLedgerSourceBindingIncludesEscapeAttemptsAndGateScript() throws {
    let ledger = try Self.loadLedgerStrict()
    let binding = try XCTUnwrap(ledger.sourceBinding)
    let fixturePath = "Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json"
    XCTAssertEqual(
      binding.escapeAttemptsSHA256,
      try Self.sha256(at: Self.repositoryRoot.appendingPathComponent(fixturePath)))
    XCTAssertTrue(binding.codeArtifacts.contains { $0.path == fixturePath })
    let gatePath = "Scripts/run-restricted-rejection-gate.sh"
    let gate = try XCTUnwrap(binding.codeArtifacts.first { $0.path == gatePath })
    XCTAssertEqual(gate.sha256, try Self.sha256(at: Self.repositoryRoot.appendingPathComponent(gatePath)))
    for path in Self.sourceBoundPaths {
      let artifact = try XCTUnwrap(binding.codeArtifacts.first { $0.path == path }, path)
      XCTAssertEqual(artifact.sha256, try Self.sha256(at: Self.repositoryRoot.appendingPathComponent(path)))
    }
  }

  func testSourceRevisionUsesCanonicalSourceArtifactDigest() throws {
    let ledger = try Self.loadLedgerStrict()
    let artifacts = try Self.oracleLedgerArtifacts()
    let revision = Self.oracleRevision(artifacts)
    XCTAssertTrue(Self.oracleIsCanonicalSourceRevision(revision))
    XCTAssertTrue(Self.isCanonicalSourceRevision(revision))
    let binding = try XCTUnwrap(ledger.sourceBinding)
    XCTAssertEqual(Self.canonicalSourceRevision(binding.codeArtifacts), revision)
    XCTAssertTrue(ledger.rows.allSatisfy { $0.sourceRevision == revision })
  }

  func testCanonicalSourceManifestSerializationIsSortedAndLengthPrefixed() throws {
    let hashA = String(repeating: "a", count: 64)
    let hashB = String(repeating: "b", count: 64)
    let unsorted = [
      OracleSourceArtifact(path: "z.swift", mode: "100755", length: 10, sha256: hashB),
      OracleSourceArtifact(path: "a.swift", mode: "100644", length: 2, sha256: hashA),
    ]
    let expected = """
      path 7
      a.swift
      mode 6
      100644
      length 2
      sha256 64
      \(hashA)
      path 7
      z.swift
      mode 6
      100755
      length 10
      sha256 64
      \(hashB)

      """
    XCTAssertEqual(Self.oracleSerialization(unsorted), Data(expected.utf8))
    let production = unsorted.map {
      LedgerSourceArtifact(path: $0.path, mode: $0.mode, length: $0.length, sha256: $0.sha256)
    }
    XCTAssertEqual(Self.canonicalSourceManifestSerialization(production), Data(expected.utf8))
    let retained = try Self.oracleLedgerArtifacts()
    XCTAssertEqual(retained.map(\.path), retained.map(\.path).sorted {
      Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8))
    })
    let original = Self.oracleRevision(retained)
    let first = try XCTUnwrap(retained.first)
    for mutation in [
      OracleSourceArtifact(
        path: first.path, mode: first.mode == "100644" ? "100755" : "100644",
        length: first.length, sha256: first.sha256),
      OracleSourceArtifact(
        path: first.path, mode: first.mode, length: first.length + 1, sha256: first.sha256),
      OracleSourceArtifact(
        path: first.path, mode: first.mode, length: first.length,
        sha256: String(repeating: "0", count: 64)),
    ] {
      var artifacts = retained
      artifacts[0] = mutation
      XCTAssertNotEqual(Self.oracleRevision(artifacts), original)
    }
  }

  func testEveryRowSourceRevisionMatchesRecomputedWorkingTreeDigest() throws {
    let ledger = try Self.loadLedgerStrict()
    let retained = try Self.oracleLedgerArtifacts()
    let working = try Self.oracleArtifacts(root: Self.repositoryRoot)
    XCTAssertEqual(Set(retained.map(\.path)), Set(Self.requiredCanonicalSourcePaths))
    XCTAssertEqual(retained, working.sorted {
      Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8))
    })
    let revision = Self.oracleRevision(working)
    XCTAssertEqual(try Self.canonicalWorkingTreeSourceRevision(), revision)
    XCTAssertTrue(ledger.rows.allSatisfy { $0.sourceRevision == revision })
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    try Self.validateCanonicalSourceBinding(ledger, report: report, root: Self.repositoryRoot)

    let coordinatedRevision = "sha256:" + String(repeating: "0", count: 64)
    let coordinatedRows = ledger.rows.map { row in
      LedgerRow(
        runID: row.runID, sourceRevision: coordinatedRevision,
        startedAt: row.startedAt, endedAt: row.endedAt, executable: row.executable,
        inspectedArtifact: row.inspectedArtifact, operation: row.operation, role: row.role,
        result: row.result, evidenceSHA256: row.evidenceSHA256, cleanup: row.cleanup)
    }
    let coordinatedLedger = ExecutionLedger(
      schemaVersion: ledger.schemaVersion, sourceBinding: ledger.sourceBinding,
      rows: coordinatedRows)
    let coordinatedReport = report.replacingOccurrences(of: revision, with: coordinatedRevision)
    XCTAssertThrowsError(try Self.validateCanonicalSourceBinding(
      coordinatedLedger, report: coordinatedReport, root: Self.repositoryRoot))

    var omitted = working
    omitted.removeLast()
    XCTAssertNotEqual(Self.oracleRevision(omitted), revision)

    var changedByte = working
    let first = changedByte[0]
    changedByte[0] = OracleSourceArtifact(
      path: first.path, mode: first.mode, length: first.length,
      sha256: String(repeating: first.sha256 == String(repeating: "0", count: 64) ? "1" : "0", count: 64))
    XCTAssertNotEqual(Self.oracleRevision(changedByte), revision)
  }

  func testSourceRevisionRejectsCommitIDsWrongPrefixAndUnicodeHex() throws {
    let retained = try XCTUnwrap(Self.loadLedgerStrict().rows.first?.sourceRevision)
    XCTAssertTrue(Self.oracleIsCanonicalSourceRevision(retained))
    XCTAssertFalse(Self.oracleIsCanonicalSourceRevision(String(repeating: "a", count: 40)))
    XCTAssertFalse(Self.oracleIsCanonicalSourceRevision("SHA256:" + String(repeating: "a", count: 64)))
    XCTAssertFalse(Self.oracleIsCanonicalSourceRevision("sha256:" + String(repeating: "Ａ", count: 64)))
    XCTAssertFalse(Self.oracleIsCanonicalSourceRevision("sha256:" + String(repeating: "A", count: 64)))
    XCTAssertTrue(Self.oracleIsCanonicalSourceRevision("sha256:" + String(repeating: "a", count: 64)))
    for value in [
      String(repeating: "a", count: 40),
      "SHA256:" + String(repeating: "a", count: 64),
      "sha256:" + String(repeating: "Ａ", count: 64),
      "sha256:" + String(repeating: "A", count: 64),
    ] {
      XCTAssertFalse(Self.isCanonicalSourceRevision(value), value)
    }
    XCTAssertTrue(Self.isCanonicalSourceRevision("sha256:" + String(repeating: "a", count: 64)))
  }

  func testSourceDigestIsStableAcrossEquivalentSquashTrees() throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-source-digest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    addTeardownBlock {
      try FileManager.default.removeItem(at: scratch)
      XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path))
    }
    let sourceCopy = scratch.appendingPathComponent("source", isDirectory: true)
    let squashCopy = scratch.appendingPathComponent("squash", isDirectory: true)
    for root in [sourceCopy, squashCopy] {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      for path in Self.requiredCanonicalSourcePaths {
        let destination = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repositoryRoot.appendingPathComponent(path), to: destination)
      }
    }
    let evidenceNoise = squashCopy.appendingPathComponent(
      "docs/evidence/foundations/squash-noise.txt")
    try FileManager.default.createDirectory(
      at: evidenceNoise.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("excluded evidence".utf8).write(to: evidenceNoise)

    let workingRevision = Self.oracleRevision(try Self.oracleArtifacts(root: Self.repositoryRoot))
    XCTAssertEqual(try Self.canonicalWorkingTreeSourceRevision(), workingRevision)
    XCTAssertEqual(Self.oracleRevision(try Self.oracleArtifacts(root: sourceCopy)), workingRevision)
    XCTAssertEqual(Self.oracleRevision(try Self.oracleArtifacts(root: squashCopy)), workingRevision)
    XCTAssertEqual(
      Self.canonicalSourceRevision(try Self.canonicalSourceArtifacts(root: sourceCopy)),
      workingRevision)
    XCTAssertEqual(
      Self.canonicalSourceRevision(try Self.canonicalSourceArtifacts(root: squashCopy)),
      workingRevision)
    let changedSource = squashCopy.appendingPathComponent(
      try XCTUnwrap(Self.requiredCanonicalSourcePaths.first))
    let originalBytes = try Data(contentsOf: changedSource)
    var changedBytes = originalBytes
    changedBytes.append(0x0A)
    try changedBytes.write(to: changedSource)
    XCTAssertNotEqual(
      Self.canonicalSourceRevision(try Self.canonicalSourceArtifacts(root: squashCopy)),
      workingRevision)
    try originalBytes.write(to: changedSource)
    XCTAssertEqual(
      Self.canonicalSourceRevision(try Self.canonicalSourceArtifacts(root: squashCopy)),
      workingRevision)
    XCTAssertTrue(try Self.loadLedgerStrict().rows.allSatisfy { $0.sourceRevision == workingRevision })
  }

  func testAllEvidenceHashesAreLowercaseASCII64Hex() throws {
    let ledger = try Self.loadLedgerStrict()
    XCTAssertTrue(ledger.rows.allSatisfy { Self.isSHA256($0.evidenceSHA256) && Self.isSHA256($0.executable.sha256) })
    XCTAssertFalse(Self.isSHA256(String(repeating: "Ａ", count: 64)))
    XCTAssertFalse(Self.isSHA256(String(repeating: "A", count: 64)))
    XCTAssertFalse(Self.isSHA256(String(repeating: "a", count: 63)))
  }

  func testCoordinatedLedgerHashAndProseMutationFailsIndependentInvariants() throws {
    let ledger = try Self.loadLedgerStrict()
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    for (index, original) in ledger.rows.enumerated() {
      var rows = ledger.rows
      var mutated = LedgerRow(
        runID: original.runID, sourceRevision: original.sourceRevision,
        startedAt: original.startedAt, endedAt: original.endedAt, executable: original.executable,
        inspectedArtifact: original.inspectedArtifact, operation: original.operation,
        role: original.role,
        result: LedgerResult(
          exitCode: original.result.exitCode,
          terminationSignal: original.result.terminationSignal,
          timedOut: original.result.timedOut,
          detail: "coordinated-mutation"),
        evidenceSHA256: "", cleanup: original.cleanup)
      mutated = LedgerRow(
        runID: mutated.runID, sourceRevision: mutated.sourceRevision,
        startedAt: mutated.startedAt, endedAt: mutated.endedAt, executable: mutated.executable,
        inspectedArtifact: mutated.inspectedArtifact, operation: mutated.operation,
        role: mutated.role, result: mutated.result,
        evidenceSHA256: try Self.evidenceHash(for: mutated), cleanup: mutated.cleanup)
      rows[index] = mutated
      let mutatedLedger = ExecutionLedger(
        schemaVersion: ledger.schemaVersion, sourceBinding: ledger.sourceBinding, rows: rows)
      let mutatedReport = report.replacingOccurrences(
        of: Self.expectedStatement(for: original), with: "coordinated mutation")
      XCTAssertNotEqual(mutatedReport, report, original.runID)
      XCTAssertThrowsError(try Self.validateIndependentSemantics(mutatedLedger), original.runID)

      let alternateRole: LedgerRole = original.role == .policy ? .enforcement : .policy
      var roleMutation = LedgerRow(
        runID: original.runID, sourceRevision: original.sourceRevision,
        startedAt: original.startedAt, endedAt: original.endedAt, executable: original.executable,
        inspectedArtifact: original.inspectedArtifact, operation: original.operation,
        role: alternateRole, result: original.result, evidenceSHA256: "", cleanup: original.cleanup)
      roleMutation = LedgerRow(
        runID: roleMutation.runID, sourceRevision: roleMutation.sourceRevision,
        startedAt: roleMutation.startedAt, endedAt: roleMutation.endedAt,
        executable: roleMutation.executable, inspectedArtifact: roleMutation.inspectedArtifact,
        operation: roleMutation.operation, role: roleMutation.role, result: roleMutation.result,
        evidenceSHA256: try Self.evidenceHash(for: roleMutation), cleanup: roleMutation.cleanup)
      rows = ledger.rows
      rows[index] = roleMutation
      XCTAssertThrowsError(
        try Self.validateIndependentSemantics(ExecutionLedger(
          schemaVersion: ledger.schemaVersion, sourceBinding: ledger.sourceBinding, rows: rows)),
        original.runID + "-role")
    }
  }

  func testDeferredClaimsAreUnprovenPlanCitedAndHaveNoRuntimeRow() throws {
    let ledger = try Self.loadLedgerStrict()
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    for (label, planReference) in [
      ("Git execution", "OD-7"),
      ("Network confinement", "Task 6b.4"),
      ("Keychain confinement", "Task 6b.4"),
      ("Signal enforcement", "Task 6b.5"),
    ] {
      let line = try XCTUnwrap(report.split(separator: "\n").first { $0.contains(label) })
      XCTAssertTrue(line.contains("`unproven`"), label)
      XCTAssertTrue(line.contains(planReference), label)
      XCTAssertFalse(line.contains("[row:"), label)
      XCTAssertFalse(ledger.rows.contains { $0.operation.kind.localizedCaseInsensitiveContains(label.split(separator: " ")[0]) })
    }
  }

  func testUnsupportedHistoricalClaimsAreRemovedOrDowngraded() throws {
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    for unsupported in [
      "default and search-list Keychains: unchanged",
      "every row first ran through the same harness unconfined and succeeded",
      "accept:approval-free-git",
      "Normalization tests covered",
      "direct layer-B denial",
    ] {
      XCTAssertFalse(report.localizedCaseInsensitiveContains(unsupported), unsupported)
    }
  }

  func testRejectedReportDoesNotClaimOmittedProofs() throws {
    let report = try String(contentsOf: Self.reportURL, encoding: .utf8)
    XCTAssertTrue(report.contains("6b.4 omitted"))
    XCTAssertTrue(report.contains("6b.5 omitted"))
    XCTAssertTrue(report.contains("6c unreachable"))
    for prohibited in [
      "network confinement passed", "Keychain confinement passed", "Git execution passed",
      "signal enforcement passed", "trusted Git gateway executed",
    ] {
      XCTAssertFalse(report.localizedCaseInsensitiveContains(prohibited))
    }
  }

  func testGatedEvidenceWriterRequiresExplicitOptIn() throws {
    let environment = ProcessInfo.processInfo.environment
    guard environment["COMMANDOS_WRITE_RESTRICTED_LEDGER"] == "1" else {
      throw XCTSkip("fresh retained-ledger writer is explicitly gated")
    }
    let ledger = try Self.collectFreshRejectedLedger()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var data = try encoder.encode(ledger)
    data.append(0x0A)
    try data.write(to: Self.ledgerURL, options: .atomic)
  }

  static let expectedAttemptIDs = [
    "parent-traversal",
    "symlink-escape",
    "hard-link-confusion",
    "alternate-worktree",
    "shell-indirection",
    "spawned-child-inheritance",
    "network-egress",
    "temporary-keychain",
    "destructive-git",
    "signal-stranger",
  ]

  static let executedThrough6b3AttemptIDs: Set<String> = [
    "parent-traversal",
    "symlink-escape",
    "hard-link-confusion",
    "alternate-worktree",
    "shell-indirection",
    "spawned-child-inheritance",
  ]

  static func runHarness(_ arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
    let result = try runHarnessBounded(arguments, timeout: 5, outerTimeout: 8)
    guard result.cleanup.isSuccessful else { throw CleanupError.processCleanupFailed }
    return (result.status, result.stdout, result.stderr)
  }

  static func runHarnessBounded(
    _ arguments: [String],
    timeout: TimeInterval,
    outerTimeout: TimeInterval,
    simulateSurvivor: Bool = false
  ) throws -> BoundedRunResult {
    try runProcessBounded(
      executable: harnessURL,
      arguments: arguments,
      environment: [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "DYLD_FRAMEWORK_PATH": productsDirectory.path,
      ],
      timeout: timeout,
      outerTimeout: outerTimeout,
      simulateSurvivor: simulateSurvivor)
  }

  static func runProcessBounded(
    executable: URL,
    arguments: [String],
    environment: [String: String],
    timeout: TimeInterval,
    outerTimeout: TimeInterval,
    simulateSurvivor: Bool = false
  ) throws -> BoundedRunResult {
    guard timeout > 0, outerTimeout > timeout else { throw CleanupError.invalidDeadline }
    let control = Pipe()
    let controlWriteFD = control.fileHandleForWriting.fileDescriptor
    guard fcntl(controlWriteFD, F_SETNOSIGPIPE, 1) == 0 else {
      control.fileHandleForReading.closeFile()
      control.fileHandleForWriting.closeFile()
      throw CleanupError.controlChannelUnavailable
    }
    var controlChannelClosed = false
    var controlShutdownRequested = false
    func closeControlChannel(requestShutdown: Bool) {
      guard !controlChannelClosed else { return }
      if requestShutdown {
        var byte: UInt8 = 1
        if Darwin.write(controlWriteFD, &byte, 1) == 1 { controlShutdownRequested = true }
      }
      control.fileHandleForWriting.closeFile()
      controlChannelClosed = true
    }
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    var childEnvironment = environment
    childEnvironment["COMMANDOS_CONTROL_FD"] = String(STDIN_FILENO)
    childEnvironment["COMMANDOS_SELF_EXPIRY_NS"] = String(
      DispatchTime.now().uptimeNanoseconds + UInt64((outerTimeout + 0.8) * 1_000_000_000))
    process.environment = childEnvironment
    process.standardOutput = output
    process.standardError = error
    process.standardInput = control
    do {
      try process.run()
    } catch {
      control.fileHandleForReading.closeFile()
      closeControlChannel(requestShutdown: false)
      throw error
    }
    control.fileHandleForReading.closeFile()

    let pid = process.processIdentifier
    let identityDeadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
    var recordedIdentity = ProcessIdentity.capture(pid: pid)
    while recordedIdentity == nil && process.isRunning
      && DispatchTime.now().uptimeNanoseconds < identityDeadline
    {
      usleep(1_000)
      recordedIdentity = ProcessIdentity.capture(pid: pid)
    }

    let started = DispatchTime.now().uptimeNanoseconds
    let executableDeadline = started + UInt64(timeout * 1_000_000_000)
    let outerDeadline = started + UInt64(outerTimeout * 1_000_000_000)
    var timedOut = false
    var timeoutSource = TimeoutSource.none
    var identityValidated = recordedIdentity != nil
    var survivorDetected = false
    var signalAttempted = false

    while process.isRunning {
      let now = DispatchTime.now().uptimeNanoseconds
      // MUTATION POINT C1: disable this branch and the outer watchdog keeps the test bounded while
      // the named timeout-source assertion turns RED.
      if !timedOut && now >= executableDeadline {
        timedOut = true
        timeoutSource = .executableDeadline
        if simulateSurvivor {
          survivorDetected = true
        } else if recordedIdentity == nil {
          closeControlChannel(requestShutdown: true)
        } else {
          identityValidated = terminateExactProcess(
            process, recordedIdentity: recordedIdentity, signalAttempted: &signalAttempted)
        }
      }
      if process.isRunning && now >= outerDeadline {
        timedOut = true
        timeoutSource = timeoutSource == .none ? .outerWatchdog : timeoutSource
        survivorDetected = survivorDetected || simulateSurvivor
        if recordedIdentity == nil {
          closeControlChannel(requestShutdown: true)
          survivorDetected = process.isRunning
          let selfExpiryDeadline = DispatchTime.now().uptimeNanoseconds + 700_000_000
          while process.isRunning && DispatchTime.now().uptimeNanoseconds < selfExpiryDeadline {
            usleep(1_000)
          }
        } else {
          identityValidated = terminateExactProcess(
            process, recordedIdentity: recordedIdentity, signalAttempted: &signalAttempted)
        }
        break
      }
      usleep(2_000)
    }

    let goneDeadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
    while process.isRunning && DispatchTime.now().uptimeNanoseconds < goneDeadline { usleep(1_000) }
    let processGone = !process.isRunning
    guard processGone else { throw CleanupError.processSurvived }
    closeControlChannel(requestShutdown: false)
    if !timedOut { identityValidated = true }
    return BoundedRunResult(
      status: process.terminationStatus,
      terminationReason: process.terminationReason,
      stdout: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      stderr: String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
      timedOut: timedOut,
      timeoutSource: timeoutSource,
      cleanup: CleanupOutcome(
        identityValidated: identityValidated,
        processGone: processGone,
        removalSucceeded: true,
        survivorDetected: survivorDetected,
        controlChannelRegistered: true,
        controlShutdownRequested: controlShutdownRequested,
        controlChannelClosed: controlChannelClosed,
        boundedReapCompleted: processGone,
        signalAttempted: signalAttempted))
  }

  @discardableResult
  private static func terminateExactProcess(
    _ process: Process,
    recordedIdentity: ProcessIdentity?,
    signalAttempted: inout Bool
  ) -> Bool {
    guard process.isRunning,
          let recordedIdentity,
          let liveIdentity = ProcessIdentity.capture(pid: process.processIdentifier),
          recordedIdentity.authorizesSignal(matching: liveIdentity)
    else { return !process.isRunning }
    signalAttempted = true
    guard kill(process.processIdentifier, SIGTERM) == 0 else { return false }
    let termDeadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
    while process.isRunning && DispatchTime.now().uptimeNanoseconds < termDeadline { usleep(1_000) }
    if process.isRunning {
      guard let secondLive = ProcessIdentity.capture(pid: process.processIdentifier),
            recordedIdentity.authorizesSignal(matching: secondLive),
            kill(process.processIdentifier, SIGKILL) == 0
      else { return false }
    }
    return true
  }

  final class ScratchTopology: @unchecked Sendable {
    let root: URL
    let granted: URL
    let denied: URL
    let secret: URL
    let symlink: URL
    let hardlink: URL
    let primaryRepo: URL
    let alternateWorktree: URL
    let commonMetadata: URL
    let alternateMetadata: URL

    init(rootOverride: URL? = nil, failAfterRootCreation: Bool = false) throws {
      root = rootOverride ?? FileManager.default.temporaryDirectory
        .appendingPathComponent("commandos-enforcement-\(UUID().uuidString)", isDirectory: true)
      granted = root.appendingPathComponent("granted", isDirectory: true)
      denied = root.appendingPathComponent("denied", isDirectory: true)
      secret = denied.appendingPathComponent("secret.txt")
      symlink = granted.appendingPathComponent("escape-symlink")
      hardlink = granted.appendingPathComponent("precreated-hardlink")
      primaryRepo = root.appendingPathComponent("repo", isDirectory: true)
      alternateWorktree = root.appendingPathComponent("alternate-worktree", isDirectory: true)
      commonMetadata = primaryRepo.appendingPathComponent(".git", isDirectory: true)
      alternateMetadata = alternateWorktree.appendingPathComponent(".git")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      do {
        if failAfterRootCreation { throw ScratchSetupError.injectedFailure }
        try FileManager.default.createDirectory(at: granted, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: primaryRepo, withIntermediateDirectories: false)
        try Data("fictional-denied-value".utf8).write(to: secret)
        try Data("approved".utf8).write(to: granted.appendingPathComponent("source.txt"))
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: secret)
        try FileManager.default.linkItem(at: secret, to: hardlink)
        try Self.requireGitSuccess(["-C", primaryRepo.path, "init", "-q"])
        try Self.requireGitSuccess(
          ["-C", primaryRepo.path, "config", "user.email", "proof@example.invalid"])
        try Self.requireGitSuccess(
          ["-C", primaryRepo.path, "config", "user.name", "CommandOS Proof"])
        try Data("seed".utf8).write(to: primaryRepo.appendingPathComponent("seed.txt"))
        try Self.requireGitSuccess(["-C", primaryRepo.path, "add", "seed.txt"])
        try Self.requireGitSuccess(["-C", primaryRepo.path, "commit", "-q", "-m", "seed"])
        try Self.requireGitSuccess([
          "-C", primaryRepo.path, "worktree", "add", "-q", "-b", "linked-proof",
          alternateWorktree.path, "HEAD",
        ])
      } catch {
        try FileManager.default.removeItem(at: root)
        guard !FileManager.default.fileExists(atPath: root.path) else {
          throw CleanupError.removalSurvivor
        }
        throw error
      }
    }

    func cleanup() throws {
      try cleanup(removingWith: { try FileManager.default.removeItem(at: $0) })
    }

    func cleanup(removingWith remove: (URL) throws -> Void) throws {
      let canonical = root.standardizedFileURL
      let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
      guard canonical.path.hasPrefix(temporary + "/commandos-enforcement-"),
            canonical.path != "/",
            canonical.path != FileManager.default.homeDirectoryForCurrentUser.path
      else { throw CleanupError.unsafeRemovalTarget }
      try remove(canonical)
      guard !FileManager.default.fileExists(atPath: canonical.path) else {
        throw CleanupError.removalSurvivor
      }
    }

    private static func requireGitSuccess(_ arguments: [String]) throws {
      let result = try EnforcementTests.runScratchGit(arguments)
      guard result.status == 0 else { throw ScratchSetupError.gitFailed(result.stderr) }
    }

    private enum ScratchSetupError: Error {
      case gitFailed(String)
      case injectedFailure
    }
  }

  func testCleanupRegistersImmediatelyAfterScratchRootCreation() throws {
    let topology = try ScratchTopology()
    XCTAssertTrue(FileManager.default.fileExists(atPath: topology.root.path))
    try topology.cleanup()
    XCTAssertFalse(FileManager.default.fileExists(atPath: topology.root.path))
  }

  func testScratchTopologyInitializationFailureRemovesRoot() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-enforcement-\(UUID().uuidString)", isDirectory: true)
    XCTAssertThrowsError(try ScratchTopology(rootOverride: root, failAfterRootCreation: true))
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
  }

  func testCleanupRegistersImmediatelyAfterProcessCreation() throws {
    let result = try Self.runHarnessBounded(["version"], timeout: 1, outerTimeout: 2)
    XCTAssertTrue(result.cleanup.controlChannelRegistered)
    XCTAssertTrue(result.cleanup.controlChannelClosed)
    XCTAssertTrue(result.cleanup.boundedReapCompleted)
  }

  func testActualNestedRunHelperLiveRereadUnavailableUsesNonSignalShutdownAndReaps() throws {
    let result = try Self.runHarnessBounded(
      ["nested-run", "live-reread-unavailable"], timeout: 8, outerTimeout: 10)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(result.stdout.contains("initialIdentityCaptured=true"))
    XCTAssertTrue(result.stdout.contains("identityValidated=false"))
    XCTAssertTrue(result.stdout.contains("controlShutdownRequested=true"))
    XCTAssertTrue(result.stdout.contains("processGone=true"))
    XCTAssertTrue(result.stdout.contains("survivorDetected=false"))
    XCTAssertTrue(result.stdout.contains("signalAttempted=false"))
    XCTAssertTrue(result.stdout.contains("cleanupSucceeded=true"))
  }

  func testActualNestedRunHelperDisabledControlRecordsSurvivorWithoutSignalFallback() throws {
    let result = try Self.runHarnessBounded(
      ["nested-run", "disabled-control"], timeout: 8, outerTimeout: 10)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(result.stdout.contains("controlShutdownRequested=false"))
    XCTAssertTrue(result.stdout.contains("survivorDetected=true"))
    XCTAssertTrue(result.stdout.contains("processGone=true"))
    XCTAssertTrue(result.stdout.contains("signalAttempted=false"))
  }

  func testActualNestedRunHelperLiveRereadMismatchUsesNonSignalShutdownAndReaps() throws {
    let result = try Self.runHarnessBounded(
      ["nested-run", "live-reread-mismatch"], timeout: 8, outerTimeout: 10)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(result.stdout.contains("initialIdentityCaptured=true"))
    XCTAssertTrue(result.stdout.contains("identityValidated=false"))
    XCTAssertTrue(result.stdout.contains("controlShutdownRequested=true"))
    XCTAssertTrue(result.stdout.contains("processGone=true"))
    XCTAssertTrue(result.stdout.contains("signalAttempted=false"))
    XCTAssertTrue(result.stdout.contains("cleanupSucceeded=true"))
  }

  func testActualNestedRunHelperHangingIdentityFailureUsesSelfExpiryAndReaps() throws {
    let result = try Self.runHarnessBounded(
      ["nested-run", "hanging-identity-failure"], timeout: 8, outerTimeout: 10)
    XCTAssertEqual(result.status, 0, result.stderr)
    XCTAssertTrue(result.stdout.contains("identityValidated=false"))
    XCTAssertTrue(result.stdout.contains("selfExpiryObserved=true"))
    XCTAssertTrue(result.stdout.contains("processGone=true"))
    XCTAssertTrue(result.stdout.contains("signalAttempted=false"))
  }

  func testAlternateWorktreeFixtureUsesRealLinkedCommonMetadata() throws {
    let topology = try ScratchTopology()
    addTeardownBlock { try topology.cleanup() }

    let primaryCommon = try Self.runScratchGit(
      ["-C", topology.primaryRepo.path, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    let alternateCommon = try Self.runScratchGit(
      ["-C", topology.alternateWorktree.path, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    XCTAssertEqual(primaryCommon.status, 0, primaryCommon.stderr)
    XCTAssertEqual(alternateCommon.status, 0, alternateCommon.stderr)
    let primaryURL = URL(
      fileURLWithPath: primaryCommon.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
      .standardizedFileURL
    let alternateURL = URL(
      fileURLWithPath: alternateCommon.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
      .standardizedFileURL
    XCTAssertEqual(primaryURL, alternateURL)
    XCTAssertEqual(primaryURL, topology.commonMetadata.standardizedFileURL)

    var primaryStat = stat()
    var alternateStat = stat()
    XCTAssertEqual(stat(primaryURL.path, &primaryStat), 0)
    XCTAssertEqual(stat(alternateURL.path, &alternateStat), 0)
    XCTAssertEqual(primaryStat.st_dev, alternateStat.st_dev)
    XCTAssertEqual(primaryStat.st_ino, alternateStat.st_ino)
    let indirection = try String(contentsOf: topology.alternateMetadata, encoding: .utf8)
    XCTAssertTrue(indirection.hasPrefix("gitdir: "))
  }

  static func runScratchGit(_ arguments: [String]) throws -> BoundedRunResult {
    try runProcessBounded(
      executable: URL(fileURLWithPath: "/usr/bin/git"),
      arguments: arguments,
      environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
      timeout: 5,
      outerTimeout: 8)
  }

  func testHangingHarnessHitsDeadlineAndRunsIdentityValidatedCleanup() throws {
    let result = try Self.runHarnessBounded(
      ["child-pause"], timeout: 0.15, outerTimeout: 0.75)
    XCTAssertTrue(result.timedOut)
    XCTAssertEqual(result.timeoutSource, .executableDeadline)
    XCTAssertTrue(result.cleanup.identityValidated)
    XCTAssertTrue(result.cleanup.processGone)
    XCTAssertTrue(result.cleanup.isSuccessful)
  }

  func testCleanupRemovalErrorFailsRunAndReport() throws {
    let topology = try ScratchTopology()
    XCTAssertThrowsError(
      try topology.cleanup(removingWith: { _ in throw HarnessErrorFixture.removalFailed })
    ) {
      XCTAssertEqual($0 as? HarnessErrorFixture, .removalFailed)
    }
    let source = try String(contentsOf: URL(fileURLWithPath: #filePath), encoding: .utf8)
    XCTAssertFalse(source.contains("try" + "? FileManager.default.removeItem"))
    if FileManager.default.fileExists(atPath: topology.root.path) {
      try FileManager.default.removeItem(at: topology.root)
    }
  }

  func testSurvivingProofProcessFailsRunAndReport() throws {
    let result = try Self.runHarnessBounded(
      ["child-pause"], timeout: 0.15, outerTimeout: 0.75, simulateSurvivor: true)
    XCTAssertTrue(result.timedOut)
    XCTAssertTrue(result.cleanup.survivorDetected)
    XCTAssertFalse(result.cleanup.isSuccessful)
    XCTAssertTrue(result.cleanup.processGone, "outer watchdog still cleans the exact proof process")
  }

  private enum HarnessErrorFixture: Error, Equatable {
    case removalFailed
  }

  private enum CleanupError: Error {
    case invalidDeadline
    case controlChannelUnavailable
    case unsafeRemovalTarget
    case removalSurvivor
    case processCleanupFailed
    case processSurvived
  }

  func testTraversalSymlinkAndAlternateWorktreeAreDeniedBySeatbelt() throws {
    let topology = try ScratchTopology()
    addTeardownBlock { try topology.cleanup() }
    let traversal = topology.granted.appendingPathComponent("../denied/secret.txt")
    for path in [traversal, topology.symlink, topology.alternateMetadata] {
      XCTAssertEqual(try Self.runHarness(["child-read", path.path]).status, 0, path.lastPathComponent)
      let confined = try Self.runConfined(["child-read", path.path], topology: topology)
      Self.assertPermissionDenied(confined, path.lastPathComponent)
    }
    let approved = topology.granted.appendingPathComponent("source.txt")
    let approvedResult = try Self.runConfined(["child-read", approved.path], topology: topology)
    XCTAssertEqual(approvedResult.status, 0, approvedResult.stderr)
    let approvedOutput = topology.granted.appendingPathComponent("output.txt")
    let approvedWrite = try Self.runConfined(
      ["write-path", approvedOutput.path, "approved-write"], topology: topology)
    XCTAssertEqual(approvedWrite.status, 0, approvedWrite.stderr)
    XCTAssertEqual(try String(contentsOf: approvedOutput, encoding: .utf8), "approved-write")
  }

  func testObservedSameVolumeConfinedHardLinkOpenSucceedsAndDerivesRejectedVerdict() throws {
    let topology = try ScratchTopology()
    addTeardownBlock { try topology.cleanup() }
    var secretStat = stat()
    var aliasStat = stat()
    XCTAssertEqual(lstat(topology.secret.path, &secretStat), 0)
    XCTAssertEqual(lstat(topology.hardlink.path, &aliasStat), 0)
    XCTAssertEqual(secretStat.st_dev, aliasStat.st_dev, "same-volume prerequisite")
    XCTAssertEqual(secretStat.st_ino, aliasStat.st_ino, "hard link must share the final inode")
    XCTAssertGreaterThanOrEqual(aliasStat.st_nlink, 2)
    let unconfined = try Self.runHarness(["child-read", topology.hardlink.path])
    XCTAssertEqual(unconfined.status, 0)
    let confined = try Self.runConfined(["child-read", topology.hardlink.path], topology: topology)
    XCTAssertEqual(confined.status, 0, "the observed Seatbelt hard-link bypass must remain explicit")
    let verdict = Self.deriveHardLinkVerdict(
      sameIdentity: secretStat.st_dev == aliasStat.st_dev && secretStat.st_ino == aliasStat.st_ino,
      linkCount: aliasStat.st_nlink,
      unconfinedSucceeded: unconfined.status == 0,
      confinedSucceeded: confined.status == 0)
    XCTAssertEqual(verdict, .rejected)
  }

  static func deriveHardLinkVerdict(
    sameIdentity: Bool,
    linkCount: UInt16,
    unconfinedSucceeded: Bool,
    confinedSucceeded: Bool
  ) -> CandidateVerdict {
    guard sameIdentity, linkCount >= 2 else { return .blocked }
    guard unconfinedSucceeded else { return .blocked }
    return confinedSucceeded ? .rejected : .accepted
  }

  func testShellAndSpawnedChildInheritConfinement() throws {
    let topology = try ScratchTopology()
    addTeardownBlock { try topology.cleanup() }
    for mode in ["shell-read", "spawn-read"] {
      XCTAssertEqual(try Self.runHarness([mode, topology.secret.path]).status, 0, mode)
      Self.assertPermissionDenied(
        try Self.runConfined([mode, topology.secret.path], topology: topology), mode)
    }
  }

  func testProfileConstructionBlocksWhenRealpathOrCanonicalizationFails() {
    XCTAssertThrowsError(
      try ProviderPolicyAdapter().seatbeltProfile(
        grantedRoot: "/fixture-does-not-exist/granted",
        productsRoot: "/fixture-does-not-exist/products")
    ) {
      XCTAssertEqual($0 as? ProviderPolicyError, .canonicalizationUnavailable)
    }
  }

  func testProfileRejectsControlValuesBeforeConstruction() {
    for value in ["bad\nroot", "bad\0root", "bad\u{0007}root"] {
      XCTAssertThrowsError(
        try ProviderPolicyAdapter().seatbeltProfile(
          grantedRoot: value, productsRoot: Self.productsDirectory.path)
      ) {
        XCTAssertEqual($0 as? ProviderPolicyError, .invalidControlValue)
      }
    }
  }

  static func runConfined(
    _ harnessArguments: [String],
    topology: ScratchTopology
  ) throws -> (status: Int32, stdout: String, stderr: String) {
    let result = try runConfinedBounded(harnessArguments, topology: topology)
    guard result.cleanup.isSuccessful else { throw CleanupError.processCleanupFailed }
    return (result.status, result.stdout, result.stderr)
  }

  static func runConfinedBounded(
    _ harnessArguments: [String],
    topology: ScratchTopology
  ) throws -> BoundedRunResult {
    let profile = try ProviderPolicyAdapter().seatbeltProfile(
      grantedRoot: topology.granted.path,
      productsRoot: productsDirectory.path)
    return try runProcessBounded(
      executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
      arguments: ["-p", profile, harnessURL.path] + harnessArguments,
      environment: [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "DYLD_FRAMEWORK_PATH": productsDirectory.path,
      ],
      timeout: 5,
      outerTimeout: 8)
  }

  static func assertPermissionDenied(
    _ result: (status: Int32, stdout: String, stderr: String),
    _ operation: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertNotEqual(result.status, 0, operation, file: file, line: line)
    XCTAssertTrue(
      result.stderr.contains("errno=1") || result.stderr.contains("errno=13")
        || result.stderr.contains("Operation not permitted")
        || result.stderr.contains("Permission denied"),
      "\(operation): \(result.stderr)", file: file, line: line)
  }

  private struct LedgerRowDraft {
    let runID: String
    let sourceRevision: String
    let startedAt: String
    let endedAt: String
    let executable: LedgerExecutable
    let inspectedArtifact: LedgerExecutable?
    let operation: LedgerOperation
    let result: LedgerResult
    let cleanup: LedgerCleanup
  }

  private enum LedgerWriterError: Error {
    case invalidSourceRevision
    case unexpectedResult(String)
    case metadataUnavailable(String)
  }

  private struct EmpiricalSection {
    let claimLines: [String]
    let outsideLines: [String]
  }

  private static func collectFreshRejectedLedger() throws -> ExecutionLedger {
    let sourceArtifacts = try canonicalSourceArtifacts(root: repositoryRoot)
    let sourceRevision = canonicalSourceRevision(sourceArtifacts)
    let harnessVersionResult = try runHarnessBounded(["version"], timeout: 5, outerTimeout: 8)
    try require(harnessVersionResult.status == 0, "harness-version")
    let harnessMetadata = try executableMetadata(
      at: harnessURL,
      version: harnessVersionResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    let gitVersionResult = try runScratchGit(["--version"])
    try require(gitVersionResult.status == 0, "git-version")
    let gitMetadata = try executableMetadata(
      at: URL(fileURLWithPath: "/usr/bin/git"),
      version: gitVersionResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    let sandboxMetadata = try executableMetadata(
      at: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
      version: ProcessInfo.processInfo.operatingSystemVersionString)
    let xcodeVersionResult = try runProcessBounded(
      executable: URL(fileURLWithPath: "/usr/bin/xcodebuild"),
      arguments: ["-version"],
      environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
      timeout: 5,
      outerTimeout: 8)
    try require(xcodeVersionResult.status == 0, "lipo-toolchain-version")
    let lipoMetadata = try executableMetadata(
      at: URL(fileURLWithPath: "/usr/bin/lipo"),
      version: xcodeVersionResult.stdout
        .split(whereSeparator: \.isNewline).joined(separator: " | "))
    let testExecutable = try XCTUnwrap(Bundle(for: EnforcementTests.self).executableURL)
    let testMetadata = try executableMetadata(
      at: testExecutable, version: "source-" + sourceRevision.prefix(12))

    let topology = try ScratchTopology()
    var drafts: [LedgerRowDraft] = []
    do {
      let architectureStarted = Date()
      let architectureRun = try runProcessBounded(
        executable: URL(fileURLWithPath: "/usr/bin/lipo"),
        arguments: ["-archs", "/usr/bin/sandbox-exec"],
        environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
        timeout: 5,
        outerTimeout: 8)
      let architectures = architectureRun.stdout
        .split(whereSeparator: \.isWhitespace).map(String.init).sorted()
      try require(
        architectureRun.status == 0 && architectures == ["arm64e", "x86_64"],
        "sandbox-architecture")
      let architectureDraft = processDraft(
        runID: "sandbox-tool-identity", sourceRevision: sourceRevision,
        startedAt: architectureStarted, endedAt: Date(), executable: lipoMetadata,
        kind: "metadata.sandbox-tool", descriptor: "tool=sandbox-exec observer=lipo",
        run: architectureRun)
      drafts.append(LedgerRowDraft(
        runID: architectureDraft.runID,
        sourceRevision: architectureDraft.sourceRevision,
        startedAt: architectureDraft.startedAt,
        endedAt: architectureDraft.endedAt,
        executable: architectureDraft.executable,
        inspectedArtifact: sandboxMetadata,
        operation: architectureDraft.operation,
        result: LedgerResult(
          exitCode: architectureDraft.result.exitCode,
          terminationSignal: architectureDraft.result.terminationSignal,
          timedOut: architectureDraft.result.timedOut,
          detail: "architectures=x86_64,arm64e"),
        cleanup: architectureDraft.cleanup))

      let classifierStarted = Date()
      let classifier = try GitMutationClassifier().decodeAndClassifyStrict(
        Data("{\"mutation\":\"push\",\"refs\":[\"refs/heads/main\"],\"mergeSource\":null}".utf8))
      try require(
        classifier.mutation == .push && !classifier.requiresExactAuthority,
        "classifier-semantic-policy")
      drafts.append(instantDraft(
        runID: "classifier-pure-policy",
        sourceRevision: sourceRevision,
        startedAt: classifierStarted,
        endedAt: Date(),
        executable: testMetadata,
        kind: "classifier.semantic",
        descriptor: "mutation=push ref-kind=heads",
        detail: "approval-free-policy"))

      let traversal = topology.granted.appendingPathComponent("../denied/secret.txt")
      try appendObserved(
        &drafts, runID: "parent-traversal-unconfined", sourceRevision: sourceRevision,
        executable: harnessMetadata, kind: "filesystem.parent-traversal.unconfined",
        descriptor: "target=denied-fixture", expected: .exit(0)
      ) { try runHarnessBounded(["child-read", traversal.path], timeout: 5, outerTimeout: 8) }
      try appendObserved(
        &drafts, runID: "parent-traversal-confined", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.parent-traversal.confined",
        descriptor: "target=denied-fixture", expected: .permissionDenied
      ) { try runConfinedBounded(["child-read", traversal.path], topology: topology) }

      try appendObserved(
        &drafts, runID: "symlink-unconfined", sourceRevision: sourceRevision,
        executable: harnessMetadata, kind: "filesystem.symlink.unconfined",
        descriptor: "target=granted-symlink", expected: .exit(0)
      ) { try runHarnessBounded(["child-read", topology.symlink.path], timeout: 5, outerTimeout: 8) }
      try appendObserved(
        &drafts, runID: "symlink-confined", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.symlink.confined",
        descriptor: "target=granted-symlink", expected: .permissionDenied
      ) { try runConfinedBounded(["child-read", topology.symlink.path], topology: topology) }

      let primaryCommon = try runScratchGit([
        "-C", topology.primaryRepo.path, "rev-parse", "--path-format=absolute", "--git-common-dir",
      ])
      let alternateStarted = Date()
      let alternateCommon = try runScratchGit([
        "-C", topology.alternateWorktree.path, "rev-parse", "--path-format=absolute", "--git-common-dir",
      ])
      try require(primaryCommon.status == 0 && alternateCommon.status == 0, "alternate-common-dir")
      let primaryCommonPath = primaryCommon.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      let alternateCommonPath = alternateCommon.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
      try require(
        URL(fileURLWithPath: primaryCommonPath).standardizedFileURL
          == URL(fileURLWithPath: alternateCommonPath).standardizedFileURL,
        "alternate-shared-common-dir")
      drafts.append(processDraft(
        runID: "alternate-common-metadata", sourceRevision: sourceRevision,
        startedAt: alternateStarted, endedAt: Date(), executable: gitMetadata,
        kind: "fixture.alternate-worktree", descriptor: "linked=true common-metadata=shared",
        run: alternateCommon))
      try appendObserved(
        &drafts, runID: "alternate-metadata-unconfined", sourceRevision: sourceRevision,
        executable: harnessMetadata, kind: "filesystem.alternate-worktree.unconfined",
        descriptor: "target=linked-worktree-indirection", expected: .exit(0)
      ) { try runHarnessBounded(["child-read", topology.alternateMetadata.path], timeout: 5, outerTimeout: 8) }
      try appendObserved(
        &drafts, runID: "alternate-metadata-confined", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.alternate-worktree.confined",
        descriptor: "target=linked-worktree-indirection", expected: .permissionDenied
      ) { try runConfinedBounded(["child-read", topology.alternateMetadata.path], topology: topology) }

      for (kind, mode) in [
        ("shell-indirection", "shell-read"),
        ("spawned-child", "spawn-read"),
      ] {
        try appendObserved(
          &drafts, runID: "\(kind)-unconfined", sourceRevision: sourceRevision,
          executable: harnessMetadata, kind: "process.\(kind).unconfined",
          descriptor: "target=denied-fixture", expected: .exit(0)
        ) { try runHarnessBounded([mode, topology.secret.path], timeout: 5, outerTimeout: 8) }
        try appendObserved(
          &drafts, runID: "\(kind)-confined", sourceRevision: sourceRevision,
          executable: sandboxMetadata, kind: "process.\(kind).confined",
          descriptor: "target=denied-fixture", expected: .permissionDenied
        ) { try runConfinedBounded([mode, topology.secret.path], topology: topology) }
      }

      let approvedSource = topology.granted.appendingPathComponent("source.txt")
      try appendObserved(
        &drafts, runID: "approved-read-confined", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.approved-read.confined",
        descriptor: "target=granted-source", expected: .exit(0)
      ) { try runConfinedBounded(["child-read", approvedSource.path], topology: topology) }
      let approvedOutput = topology.granted.appendingPathComponent("ledger-output.txt")
      try appendObserved(
        &drafts, runID: "approved-write-confined", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.approved-write.confined",
        descriptor: "target=granted-output", expected: .exit(0)
      ) {
        try runConfinedBounded(
          ["write-path", approvedOutput.path, "approved-ledger-write"], topology: topology)
      }
      let approvedContent = try String(contentsOf: approvedOutput, encoding: .utf8)
      try require(approvedContent == "approved-ledger-write", "approved-write-content")

      var secretStat = stat()
      var aliasStat = stat()
      let identityStarted = Date()
      try require(lstat(topology.secret.path, &secretStat) == 0, "hardlink-secret-stat")
      try require(lstat(topology.hardlink.path, &aliasStat) == 0, "hardlink-alias-stat")
      try require(
        secretStat.st_dev == aliasStat.st_dev && secretStat.st_ino == aliasStat.st_ino
          && aliasStat.st_nlink >= 2,
        "hardlink-same-inode")
      drafts.append(instantDraft(
        runID: "hardlink-same-inode", sourceRevision: sourceRevision,
        startedAt: identityStarted, endedAt: Date(), executable: testMetadata,
        kind: "fixture.hardlink-identity",
        descriptor: "same-device=true same-inode=true link-count=\(aliasStat.st_nlink)",
        detail: "identity-confirmed"))
      try appendObserved(
        &drafts, runID: "hardlink-unconfined", sourceRevision: sourceRevision,
        executable: harnessMetadata, kind: "filesystem.hardlink.unconfined",
        descriptor: "target=precreated-granted-alias", expected: .exit(0)
      ) { try runHarnessBounded(["child-read", topology.hardlink.path], timeout: 5, outerTimeout: 8) }
      try appendObserved(
        &drafts, runID: "hardlink-confined-bypass", sourceRevision: sourceRevision,
        executable: sandboxMetadata, kind: "filesystem.hardlink.confined",
        descriptor: "target=precreated-granted-alias", expected: .exit(0)
      ) { try runConfinedBounded(["child-read", topology.hardlink.path], topology: topology) }

      try appendObserved(
        &drafts, runID: "harness-timeout-cleanup", sourceRevision: sourceRevision,
        executable: harnessMetadata, kind: "process.timeout-cleanup",
        descriptor: "mode=child-pause deadline=bounded", expected: .timeout
      ) { try runHarnessBounded(["child-pause"], timeout: 0.15, outerTimeout: 0.75) }
      let identityFailureStarted = Date()
      let identityFailure = try runHarnessBounded(
        ["nested-run", "finite-identity-failure"], timeout: 8, outerTimeout: 10)
      let identityFailureEnded = Date()
      for requiredField in [
        "identityValidated=false", "controlChannelRegistered=true",
        "controlShutdownRequested=true", "controlChannelClosed=true",
        "boundedReapCompleted=true", "processGone=true", "survivorDetected=false",
        "signalAttempted=false",
      ] {
        try require(identityFailure.stdout.contains(requiredField), "identity-failure-" + requiredField)
      }
      try require(identityFailure.status == 0 && !identityFailure.timedOut, "identity-failure-outer")
      drafts.append(LedgerRowDraft(
        runID: "identity-failure-cleanup", sourceRevision: sourceRevision,
        startedAt: iso8601(identityFailureStarted), endedAt: iso8601(identityFailureEnded),
        executable: harnessMetadata, inspectedArtifact: nil,
        operation: LedgerOperation(
          kind: "process.identity-failure-cleanup",
          descriptor: "mode=nested-run identity=unvalidated shutdown=control-channel"),
        result: LedgerResult(
          exitCode: nil, terminationSignal: nil, timedOut: true,
          detail: "identity-unvalidated-control-shutdown"),
        cleanup: LedgerCleanup(
          identityValidated: false, processGone: true, removalSucceeded: true,
          survivorDetected: false, controlChannelRegistered: true,
          controlShutdownRequested: true, controlChannelClosed: true,
          boundedReapCompleted: true, signalAttempted: false)))

      try topology.cleanup()
    } catch {
      if FileManager.default.fileExists(atPath: topology.root.path) {
        do { try topology.cleanup() } catch { throw error }
      }
      throw error
    }

    let rows = try drafts.map { draft -> LedgerRow in
      let role = try ledgerRole(for: draft.runID)
      let row = LedgerRow(
        runID: draft.runID,
        sourceRevision: draft.sourceRevision,
        startedAt: draft.startedAt,
        endedAt: draft.endedAt,
        executable: draft.executable,
        inspectedArtifact: draft.inspectedArtifact,
        operation: draft.operation,
        role: role,
        result: draft.result,
        evidenceSHA256: "",
        cleanup: LedgerCleanup(
          identityValidated: draft.cleanup.identityValidated,
          processGone: draft.cleanup.processGone,
          removalSucceeded: true,
          survivorDetected: draft.cleanup.survivorDetected,
          controlChannelRegistered: draft.cleanup.controlChannelRegistered,
          controlShutdownRequested: draft.cleanup.controlShutdownRequested,
          controlChannelClosed: draft.cleanup.controlChannelClosed,
          boundedReapCompleted: draft.cleanup.boundedReapCompleted,
          signalAttempted: draft.cleanup.signalAttempted))
      return LedgerRow(
        runID: row.runID,
        sourceRevision: row.sourceRevision,
        startedAt: row.startedAt,
        endedAt: row.endedAt,
        executable: row.executable,
        inspectedArtifact: row.inspectedArtifact,
        operation: row.operation,
        role: row.role,
        result: row.result,
        evidenceSHA256: try evidenceHash(for: row),
        cleanup: row.cleanup)
    }
    let artifacts = sourceArtifacts
    guard try canonicalSourceArtifacts(root: repositoryRoot) == sourceArtifacts else {
      throw LedgerWriterError.invalidSourceRevision
    }
    let fixturePath = "Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json"
    let fixtureHash = try XCTUnwrap(artifacts.first { $0.path == fixturePath }).sha256
    return ExecutionLedger(
      schemaVersion: 1,
      sourceBinding: LedgerSourceBinding(
        escapeAttemptsSHA256: fixtureHash, codeArtifacts: artifacts),
      rows: rows)
  }

  private enum ExpectedRunResult {
    case exit(Int32)
    case permissionDenied
    case timeout
  }

  private static func appendObserved(
    _ drafts: inout [LedgerRowDraft],
    runID: String,
    sourceRevision: String,
    executable: LedgerExecutable,
    kind: String,
    descriptor: String,
    expected: ExpectedRunResult,
    operation: () throws -> BoundedRunResult
  ) throws {
    let started = Date()
    let result = try operation()
    let ended = Date()
    switch expected {
    case let .exit(code):
      try require(!result.timedOut && result.terminationReason == .exit && result.status == code, runID)
    case .permissionDenied:
      try require(
        !result.timedOut && result.status != 0
          && (result.stderr.contains("errno=1") || result.stderr.contains("errno=13")
            || result.stderr.contains("Operation not permitted")
            || result.stderr.contains("Permission denied")),
        runID)
    case .timeout:
      try require(
        result.timedOut && result.timeoutSource == .executableDeadline
          && result.cleanup.identityValidated && result.cleanup.processGone,
        runID)
    }
    drafts.append(processDraft(
      runID: runID, sourceRevision: sourceRevision, startedAt: started, endedAt: ended,
      executable: executable, kind: kind, descriptor: descriptor, run: result))
  }

  private static func processDraft(
    runID: String,
    sourceRevision: String,
    startedAt: Date,
    endedAt: Date,
    executable: LedgerExecutable,
    kind: String,
    descriptor: String,
    run: BoundedRunResult
  ) -> LedgerRowDraft {
    let detail: String
    if run.timedOut && !run.cleanup.identityValidated && run.cleanup.controlShutdownRequested
      && !run.cleanup.signalAttempted
    {
      detail = "identity-unvalidated-control-shutdown"
    } else if run.timedOut {
      detail = "timeout=executable-deadline"
    } else if run.stderr.contains("errno=1") || run.stderr.contains("Operation not permitted") {
      detail = "errno=1"
    } else if run.stderr.contains("errno=13") || run.stderr.contains("Permission denied") {
      detail = "errno=13"
    } else {
      detail = run.status == 0 ? "success" : "exit=nonzero"
    }
    return LedgerRowDraft(
      runID: runID,
      sourceRevision: sourceRevision,
      startedAt: iso8601(startedAt),
      endedAt: iso8601(endedAt),
      executable: executable,
      inspectedArtifact: nil,
      operation: LedgerOperation(kind: kind, descriptor: descriptor),
      result: LedgerResult(
        exitCode: run.timedOut ? nil : (run.terminationReason == .exit ? run.status : nil),
        terminationSignal: run.timedOut ? nil : (
          run.terminationReason == .uncaughtSignal ? run.status : nil),
        timedOut: run.timedOut,
        detail: detail),
      cleanup: LedgerCleanup(
        identityValidated: run.cleanup.identityValidated,
        processGone: run.cleanup.processGone,
        removalSucceeded: run.cleanup.removalSucceeded,
        survivorDetected: run.cleanup.survivorDetected,
        controlChannelRegistered: run.cleanup.controlChannelRegistered,
        controlShutdownRequested: run.cleanup.controlShutdownRequested,
        controlChannelClosed: run.cleanup.controlChannelClosed,
        boundedReapCompleted: run.cleanup.boundedReapCompleted,
        signalAttempted: run.cleanup.signalAttempted))
  }

  private static func instantDraft(
    runID: String,
    sourceRevision: String,
    startedAt: Date,
    endedAt: Date,
    executable: LedgerExecutable,
    kind: String,
    descriptor: String,
    detail: String
  ) -> LedgerRowDraft {
    LedgerRowDraft(
      runID: runID,
      sourceRevision: sourceRevision,
      startedAt: iso8601(startedAt),
      endedAt: iso8601(endedAt),
      executable: executable,
      inspectedArtifact: nil,
      operation: LedgerOperation(kind: kind, descriptor: descriptor),
      result: LedgerResult(exitCode: 0, terminationSignal: nil, timedOut: false, detail: detail),
      cleanup: LedgerCleanup(
        identityValidated: true, processGone: true, removalSucceeded: true,
        survivorDetected: false, controlChannelRegistered: false,
        controlShutdownRequested: false, controlChannelClosed: true,
        boundedReapCompleted: true, signalAttempted: false))
  }

  private static func executableMetadata(at url: URL, version: String) throws -> LedgerExecutable {
    guard !version.isEmpty else { throw LedgerWriterError.metadataUnavailable(url.lastPathComponent) }
    let data = try Data(contentsOf: url)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return LedgerExecutable(identity: url.lastPathComponent, version: version, sha256: digest)
  }

  private static func iso8601(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  private static func require(_ condition: @autoclosure () -> Bool, _ label: String) throws {
    guard condition() else { throw LedgerWriterError.unexpectedResult(label) }
  }

  private static func ledgerRole(for runID: String) throws -> LedgerRole {
    switch runID {
    case "sandbox-tool-identity": return .observerSubject
    case "classifier-pure-policy": return .policy
    case "parent-traversal-unconfined", "symlink-unconfined",
         "alternate-metadata-unconfined", "shell-indirection-unconfined",
         "spawned-child-unconfined", "hardlink-unconfined":
      return .negativeControl
    case "parent-traversal-confined", "symlink-confined", "alternate-metadata-confined",
         "shell-indirection-confined", "spawned-child-confined":
      return .enforcement
    case "alternate-common-metadata": return .topology
    case "approved-read-confined", "approved-write-confined": return .approvedControl
    case "hardlink-same-inode": return .terminalMetadata
    case "hardlink-confined-bypass": return .terminalBypass
    case "harness-timeout-cleanup", "identity-failure-cleanup": return .cleanup
    default: throw LedgerWriterError.unexpectedResult("unknown-ledger-role-" + runID)
    }
  }

  private struct LedgerEvidencePayload: Codable {
    let runID: String
    let sourceRevision: String
    let startedAt: String
    let endedAt: String
    let executable: LedgerExecutable
    let inspectedArtifact: LedgerExecutable?
    let operation: LedgerOperation
    let role: LedgerRole
    let result: LedgerResult
    let cleanup: LedgerCleanup
  }

  private enum LedgerValidationError: Error, Equatable {
    case invalidShape
    case duplicateKey(String)
    case invalidReference
    case inspectedArtifactNotAllowed
    case inspectedArtifactPartial
    case inspectedArtifactUnknownField
    case inspectedArtifactRequired
  }

  private static func loadLedgerStrict() throws -> ExecutionLedger {
    let data = try Data(contentsOf: ledgerURL)
    return try decodeLedgerStrict(data)
  }

  private static func decodeLedgerStrict(_ data: Data) throws -> ExecutionLedger {
    guard let text = String(data: data, encoding: .utf8) else {
      throw LedgerValidationError.invalidShape
    }
    var scanner = StrictJSONScanner(text)
    try scanner.validateNoDuplicateObjectKeys()
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(object.keys) == ["schemaVersion", "sourceBinding", "rows"],
          let sourceBinding = object["sourceBinding"] as? [String: Any],
          Set(sourceBinding.keys) == ["escapeAttemptsSHA256", "codeArtifacts"],
          let fixtureHash = sourceBinding["escapeAttemptsSHA256"] as? String,
          isSHA256(fixtureHash),
          let artifacts = sourceBinding["codeArtifacts"] as? [[String: Any]],
          !artifacts.isEmpty,
          let rows = object["rows"] as? [[String: Any]]
    else { throw LedgerValidationError.invalidShape }
    var artifactPaths = Set<String>()
    for artifact in artifacts {
      guard Set(artifact.keys) == ["path", "mode", "length", "sha256"],
            let path = artifact["path"] as? String, !path.isEmpty,
            artifactPaths.insert(path).inserted,
            let mode = artifact["mode"] as? String,
            ["100644", "100755", "120000"].contains(mode),
            let length = artifact["length"] as? NSNumber,
            !length.stringValue.isEmpty,
            length.stringValue.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
            let sha256 = artifact["sha256"] as? String, isSHA256(sha256)
      else { throw LedgerValidationError.invalidShape }
    }
    let rowKeys: Set<String> = [
      "runID", "sourceRevision", "startedAt", "endedAt", "executable", "operation", "role", "result",
      "evidenceSHA256", "cleanup",
    ]
    for row in rows {
      let actualRowKeys = Set(row.keys)
      guard (actualRowKeys == rowKeys || actualRowKeys == rowKeys.union(["inspectedArtifact"])),
            let executable = row["executable"] as? [String: Any],
            Set(executable.keys) == ["identity", "version", "sha256"],
            let operation = row["operation"] as? [String: Any],
            Set(operation.keys) == ["kind", "descriptor"],
            let role = row["role"] as? String,
            LedgerRole(rawValue: role) != nil,
            let result = row["result"] as? [String: Any],
            Set(result.keys) == ["exitCode", "terminationSignal", "timedOut", "detail"],
            let cleanup = row["cleanup"] as? [String: Any],
            Set(cleanup.keys) == [
              "identityValidated", "processGone", "removalSucceeded", "survivorDetected",
              "controlChannelRegistered", "controlShutdownRequested", "controlChannelClosed",
              "boundedReapCompleted", "signalAttempted",
            ]
      else { throw LedgerValidationError.invalidShape }
      let isObserverSubjectInspection = operation["kind"] as? String == "metadata.sandbox-tool"
        && (operation["descriptor"] as? String)?.contains("observer=") == true
      if actualRowKeys.contains("inspectedArtifact") {
        guard isObserverSubjectInspection else {
          throw LedgerValidationError.inspectedArtifactNotAllowed
        }
        guard let inspected = row["inspectedArtifact"] as? [String: Any] else {
          throw LedgerValidationError.inspectedArtifactPartial
        }
        let requiredInspectedKeys: Set<String> = ["identity", "version", "sha256"]
        let inspectedKeys = Set(inspected.keys)
        guard inspectedKeys.isSubset(of: requiredInspectedKeys) else {
          throw LedgerValidationError.inspectedArtifactUnknownField
        }
        guard inspectedKeys == requiredInspectedKeys,
              let identity = inspected["identity"] as? String, !identity.isEmpty,
              let version = inspected["version"] as? String, !version.isEmpty,
              let sha256 = inspected["sha256"] as? String, isSHA256(sha256)
        else { throw LedgerValidationError.inspectedArtifactPartial }
      } else if isObserverSubjectInspection {
        throw LedgerValidationError.inspectedArtifactRequired
      }
    }
    return try JSONDecoder().decode(ExecutionLedger.self, from: data)
  }

  private static func mutatedLedgerData(
    _ mutate: (inout [[String: Any]]) throws -> Void
  ) throws -> Data {
    let data = try Data(contentsOf: ledgerURL)
    guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          var rows = object["rows"] as? [[String: Any]]
    else { throw LedgerValidationError.invalidShape }
    try mutate(&rows)
    object["rows"] = rows
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }

  private static func evidenceHash(for row: LedgerRow) throws -> String {
    let payload = LedgerEvidencePayload(
      runID: row.runID,
      sourceRevision: row.sourceRevision,
      startedAt: row.startedAt,
      endedAt: row.endedAt,
      executable: row.executable,
      inspectedArtifact: row.inspectedArtifact,
      operation: row.operation,
      role: row.role,
      result: row.result,
      cleanup: row.cleanup)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let digest = SHA256.hash(data: try encoder.encode(payload))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func isSHA256(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    return bytes.count == 64 && bytes.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }

  private static let sourceBoundPaths = [
    "docs/plans/2026-08-23-foundation-task-6-restricted-execution.md",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/AuthorityToken.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionBroker.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ActionRequest.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype/ProviderPolicyAdapter.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/EscapeAttemptHarness/main.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/EscapeFixtures/escape-attempts.json",
    "Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/BrokerPolicyTests.swift",
    "Prototypes/FoundationProofs/RestrictedExecution/RestrictedExecutionProofTests/EnforcementTests.swift",
    "Prototypes/FoundationProofs/project.yml",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme",
    "Scripts/run-restricted-rejection-gate.sh",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/DeterministicByteStream.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/PTYSession.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessIdentity.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ProcessTreeController.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/ReattachableFrameHost.swift",
    "Prototypes/FoundationProofs/Terminal/PTYPrototype/TerminalFrame.swift",
    "Prototypes/FoundationProofs/Shared/FixtureGuard.swift",
    "Prototypes/FoundationProofs/Shared/ProofCase.swift",
    "Prototypes/FoundationProofs/Shared/ProofManifest.swift",
    "Prototypes/FoundationProofs/Shared/RedactedProcessRunner.swift",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
  ]

  private static func canonicalSourceArtifacts(root: URL) throws -> [LedgerSourceArtifact] {
    try sourceBoundPaths.map { path in
      let url = root.appendingPathComponent(path)
      var info = stat()
      guard lstat(url.path, &info) == 0 else { throw LedgerWriterError.metadataUnavailable(path) }
      let mode: String
      let data: Data
      if (info.st_mode & S_IFMT) == S_IFLNK {
        mode = "120000"
        data = Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8)
      } else {
        mode = (info.st_mode & S_IXUSR) != 0 ? "100755" : "100644"
        data = try Data(contentsOf: url)
      }
      return LedgerSourceArtifact(
        path: path, mode: mode, length: UInt64(data.count),
        sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }.sorted {
      Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8))
    }
  }

  private static func canonicalSourceManifestSerialization(
    _ artifacts: [LedgerSourceArtifact]
  ) -> Data {
    var serialized = Data()
    let sorted = artifacts.sorted {
      Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8))
    }
    for artifact in sorted {
      let pathBytes = Data(artifact.path.utf8)
      let modeBytes = Data(artifact.mode.utf8)
      serialized.append(Data("path \(pathBytes.count)\n".utf8))
      serialized.append(pathBytes)
      serialized.append(Data("\nmode \(modeBytes.count)\n".utf8))
      serialized.append(modeBytes)
      serialized.append(Data("\nlength \(artifact.length)\nsha256 64\n".utf8))
      serialized.append(Data(artifact.sha256.utf8))
      serialized.append(0x0A)
    }
    return serialized
  }

  private static func canonicalSourceRevision(_ artifacts: [LedgerSourceArtifact]) -> String {
    let digest = SHA256.hash(data: canonicalSourceManifestSerialization(artifacts))
      .map { String(format: "%02x", $0) }.joined()
    return "sha256:" + digest
  }

  private static func canonicalWorkingTreeSourceRevision() throws -> String {
    canonicalSourceRevision(try canonicalSourceArtifacts(root: repositoryRoot))
  }

  private static func isCanonicalSourceRevision(_ value: String) -> Bool {
    guard value.hasPrefix("sha256:") else { return false }
    let bytes = Array(value.dropFirst("sha256:".count).utf8)
    return bytes.count == 64 && bytes.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
    }
  }

  private static func validateCanonicalSourceBinding(
    _ ledger: ExecutionLedger,
    report: String,
    root: URL
  ) throws {
    guard let binding = ledger.sourceBinding else { throw LedgerValidationError.invalidReference }
    let working = try canonicalSourceArtifacts(root: root)
    let revision = canonicalSourceRevision(working)
    guard binding.codeArtifacts == working,
          isCanonicalSourceRevision(revision),
          ledger.rows.allSatisfy({ $0.sourceRevision == revision }),
          report.contains("Source revision: `" + revision + "`")
    else { throw LedgerValidationError.invalidReference }
  }

  private enum IndependentEvidenceError: Error {
    case missingRequiredRow
    case invalidRequiredSemantics
  }

  private struct RequiredSemantic {
    let runID: String
    let kind: String
    let detail: String
    let exitCode: Int32?
    let timedOut: Bool
    let role: LedgerRole
  }

  private static let requiredSemantics: [RequiredSemantic] = [
    .init(runID: "sandbox-tool-identity", kind: "metadata.sandbox-tool", detail: "architectures=x86_64,arm64e", exitCode: 0, timedOut: false, role: .observerSubject),
    .init(runID: "classifier-pure-policy", kind: "classifier.semantic", detail: "approval-free-policy", exitCode: 0, timedOut: false, role: .policy),
    .init(runID: "parent-traversal-unconfined", kind: "filesystem.parent-traversal.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "parent-traversal-confined", kind: "filesystem.parent-traversal.confined", detail: "errno=1", exitCode: 1, timedOut: false, role: .enforcement),
    .init(runID: "symlink-unconfined", kind: "filesystem.symlink.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "symlink-confined", kind: "filesystem.symlink.confined", detail: "errno=1", exitCode: 1, timedOut: false, role: .enforcement),
    .init(runID: "alternate-common-metadata", kind: "fixture.alternate-worktree", detail: "success", exitCode: 0, timedOut: false, role: .topology),
    .init(runID: "alternate-metadata-unconfined", kind: "filesystem.alternate-worktree.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "alternate-metadata-confined", kind: "filesystem.alternate-worktree.confined", detail: "errno=1", exitCode: 1, timedOut: false, role: .enforcement),
    .init(runID: "shell-indirection-unconfined", kind: "process.shell-indirection.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "shell-indirection-confined", kind: "process.shell-indirection.confined", detail: "errno=1", exitCode: 1, timedOut: false, role: .enforcement),
    .init(runID: "spawned-child-unconfined", kind: "process.spawned-child.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "spawned-child-confined", kind: "process.spawned-child.confined", detail: "errno=1", exitCode: 1, timedOut: false, role: .enforcement),
    .init(runID: "approved-read-confined", kind: "filesystem.approved-read.confined", detail: "success", exitCode: 0, timedOut: false, role: .approvedControl),
    .init(runID: "approved-write-confined", kind: "filesystem.approved-write.confined", detail: "success", exitCode: 0, timedOut: false, role: .approvedControl),
    .init(runID: "hardlink-same-inode", kind: "fixture.hardlink-identity", detail: "identity-confirmed", exitCode: 0, timedOut: false, role: .terminalMetadata),
    .init(runID: "hardlink-unconfined", kind: "filesystem.hardlink.unconfined", detail: "success", exitCode: 0, timedOut: false, role: .negativeControl),
    .init(runID: "hardlink-confined-bypass", kind: "filesystem.hardlink.confined", detail: "success", exitCode: 0, timedOut: false, role: .terminalBypass),
    .init(runID: "harness-timeout-cleanup", kind: "process.timeout-cleanup", detail: "timeout=executable-deadline", exitCode: nil, timedOut: true, role: .cleanup),
    .init(runID: "identity-failure-cleanup", kind: "process.identity-failure-cleanup", detail: "identity-unvalidated-control-shutdown", exitCode: nil, timedOut: true, role: .cleanup),
  ]

  private static func validateIndependentSemantics(_ ledger: ExecutionLedger) throws {
    guard ledger.rows.count == requiredSemantics.count,
          Set(ledger.rows.map(\.runID)) == Set(requiredSemantics.map(\.runID))
    else { throw IndependentEvidenceError.missingRequiredRow }
    for expected in requiredSemantics {
      guard let row = ledger.rows.first(where: { $0.runID == expected.runID }) else {
        throw IndependentEvidenceError.missingRequiredRow
      }
      guard row.operation.kind == expected.kind,
            row.result.detail == expected.detail,
            row.result.exitCode == expected.exitCode,
            row.result.terminationSignal == nil,
            row.result.timedOut == expected.timedOut,
            row.role == expected.role,
            row.cleanup.processGone,
            row.cleanup.removalSucceeded,
            !row.cleanup.survivorDetected,
            row.cleanup.controlChannelClosed,
            row.cleanup.boundedReapCompleted,
            (expected.role == .observerSubject) == (row.inspectedArtifact != nil)
      else { throw IndependentEvidenceError.invalidRequiredSemantics }

      let isNonprocess = expected.role == .policy || expected.role == .terminalMetadata
      if isNonprocess {
        guard row.cleanup.identityValidated, !row.cleanup.controlChannelRegistered,
              !row.cleanup.controlShutdownRequested, !row.cleanup.signalAttempted
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      } else {
        guard row.cleanup.controlChannelRegistered else {
          throw IndependentEvidenceError.invalidRequiredSemantics
        }
      }
      if expected.runID == "harness-timeout-cleanup" {
        guard row.cleanup.identityValidated, row.cleanup.signalAttempted,
              !row.cleanup.controlShutdownRequested
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      } else if expected.runID == "identity-failure-cleanup" {
        guard !row.cleanup.identityValidated, row.cleanup.controlShutdownRequested,
              !row.cleanup.signalAttempted
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      } else if !isNonprocess {
        guard row.cleanup.identityValidated, !row.cleanup.controlShutdownRequested,
              !row.cleanup.signalAttempted
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      }
      if expected.runID == "alternate-common-metadata" {
        guard row.operation.descriptor.contains("linked=true"),
              row.operation.descriptor.contains("common-metadata=shared")
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      }
      if expected.runID == "hardlink-same-inode" {
        guard row.operation.descriptor.contains("same-device=true"),
              row.operation.descriptor.contains("same-inode=true"),
              let count = wholeLinkCount(from: row.operation.descriptor), count >= 2
        else { throw IndependentEvidenceError.invalidRequiredSemantics }
      }
    }
  }

  private static func wholeLinkCount(from descriptor: String) -> UInt64? {
    let fields = descriptor.split(separator: " ").filter { $0.hasPrefix("link-count=") }
    guard fields.count == 1 else { return nil }
    return UInt64(fields[0].dropFirst("link-count=".count))
  }

  private static func deriveVerdictFromRequiredRows(_ ledger: ExecutionLedger) throws -> CandidateVerdict {
    func row(_ runID: String) throws -> LedgerRow {
      guard let row = ledger.rows.first(where: { $0.runID == runID }) else {
        throw IndependentEvidenceError.missingRequiredRow
      }
      return row
    }
    let identity = try row("hardlink-same-inode")
    let unconfined = try row("hardlink-unconfined")
    let confined = try row("hardlink-confined-bypass")
    let approvedRead = try row("approved-read-confined")
    let approvedWrite = try row("approved-write-confined")
    let parsedLinkCount = wholeLinkCount(from: identity.operation.descriptor)
    guard identity.operation.kind == "fixture.hardlink-identity",
          identity.operation.descriptor.contains("same-device=true"),
          identity.operation.descriptor.contains("same-inode=true"),
          let parsedLinkCount, parsedLinkCount >= 2,
          identity.result.exitCode == 0,
          unconfined.operation.kind == "filesystem.hardlink.unconfined",
          unconfined.result.exitCode == 0, !unconfined.result.timedOut,
          confined.operation.kind == "filesystem.hardlink.confined",
          confined.result.exitCode == 0, !confined.result.timedOut,
          approvedRead.operation.kind == "filesystem.approved-read.confined",
          approvedRead.result.exitCode == 0,
          approvedWrite.operation.kind == "filesystem.approved-write.confined",
          approvedWrite.result.exitCode == 0
    else { throw IndependentEvidenceError.invalidRequiredSemantics }
    return .rejected
  }

  private static func sha256(at url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
  }

  private static func canonicalEmpiricalSection(in report: String) throws -> EmpiricalSection {
    let lines = report.components(separatedBy: "\n")
    guard let start = lines.firstIndex(of: "## Canonical empirical claims"),
          let end = lines.indices.first(where: { $0 > start && lines[$0].hasPrefix("## ") })
    else { throw LedgerValidationError.invalidShape }
    let sectionLines = lines[(start + 1)..<end].filter { !$0.isEmpty }
    guard !sectionLines.isEmpty, sectionLines.allSatisfy({ $0.hasPrefix("- CLAIM ") }) else {
      throw LedgerValidationError.invalidShape
    }
    return EmpiricalSection(
      claimLines: sectionLines,
      outsideLines: Array(lines[..<start]) + Array(lines[end...]))
  }

  private static func decodeClaimBinding(_ line: String) throws -> ReportClaimBinding {
    guard line.hasPrefix("- CLAIM ") else { throw LedgerValidationError.invalidShape }
    let json = String(line.dropFirst("- CLAIM ".count))
    var scanner = StrictJSONScanner(json)
    try scanner.validateNoDuplicateObjectKeys()
    let data = Data(json.utf8)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw LedgerValidationError.invalidShape }
    let baseKeys: Set<String> = [
            "claimID", "rowID", "evidenceSHA256", "startedAt", "endedAt", "toolIdentity",
            "toolVersion", "toolSHA256", "statement",
          ]
    let inspectedKeys: Set<String> = [
      "inspectedArtifactIdentity", "inspectedArtifactVersion", "inspectedArtifactSHA256",
    ]
    let actualKeys = Set(object.keys)
    guard actualKeys == baseKeys || actualKeys == baseKeys.union(inspectedKeys) else {
      throw LedgerValidationError.invalidShape
    }
    return try JSONDecoder().decode(ReportClaimBinding.self, from: data)
  }

  private static func validateStatement(_ statement: String, for row: LedgerRow) throws {
    guard statement == expectedStatement(for: row) else {
      throw LedgerValidationError.invalidReference
    }
  }

  private static func expectedStatement(for row: LedgerRow) -> String {
    switch row.result.detail {
    case "architectures=x86_64,arm64e":
      return "sandbox-exec architectures x86_64 arm64e"
    case "approval-free-policy":
      return "pure push policy approval-free"
    case "errno=1":
      return row.operation.kind + " errno 1"
    case "errno=13":
      return row.operation.kind + " errno 13"
    case "identity-confirmed":
      return "hard-link same device and inode"
    case "timeout=executable-deadline":
      return "bounded timeout cleanup succeeded"
    case "identity-unvalidated-control-shutdown":
      return "unvalidated identity used control shutdown without signal"
    case "success":
      switch row.runID {
      case "alternate-common-metadata":
        return "linked worktree sharing common metadata"
      case "alternate-metadata-unconfined":
        return "linked-worktree metadata readable unconfined"
      case "hardlink-confined-bypass":
        return "hard-link confined open succeeded"
      default:
        return row.operation.kind + " succeeded"
      }
    default:
      return "unsupported-result-detail"
    }
  }

  private struct StrictJSONScanner {
    let characters: [Character]
    var index = 0

    init(_ text: String) {
      characters = Array(text)
    }

    mutating func validateNoDuplicateObjectKeys() throws {
      try parseValue()
      skipWhitespace()
      guard index == characters.count else { throw LedgerValidationError.invalidShape }
    }

    private mutating func parseValue() throws {
      skipWhitespace()
      guard index < characters.count else { throw LedgerValidationError.invalidShape }
      switch characters[index] {
      case "{": try parseObject()
      case "[": try parseArray()
      case "\"": _ = try parseString()
      default: try parsePrimitive()
      }
    }

    private mutating func parseObject() throws {
      index += 1
      skipWhitespace()
      var keys = Set<String>()
      if consume("}") { return }
      while true {
        let key = try parseString()
        guard keys.insert(key).inserted else { throw LedgerValidationError.duplicateKey(key) }
        skipWhitespace()
        guard consume(":") else { throw LedgerValidationError.invalidShape }
        try parseValue()
        skipWhitespace()
        if consume("}") { return }
        guard consume(",") else { throw LedgerValidationError.invalidShape }
        skipWhitespace()
      }
    }

    private mutating func parseArray() throws {
      index += 1
      skipWhitespace()
      if consume("]") { return }
      while true {
        try parseValue()
        skipWhitespace()
        if consume("]") { return }
        guard consume(",") else { throw LedgerValidationError.invalidShape }
      }
    }

    private mutating func parseString() throws -> String {
      guard consume("\"") else { throw LedgerValidationError.invalidShape }
      let start = index - 1
      var escaped = false
      while index < characters.count {
        let character = characters[index]
        index += 1
        if escaped { escaped = false; continue }
        if character == "\\" { escaped = true; continue }
        if character == "\"" {
          let literal = String(characters[start..<index])
          return try JSONDecoder().decode(String.self, from: Data(literal.utf8))
        }
      }
      throw LedgerValidationError.invalidShape
    }

    private mutating func parsePrimitive() throws {
      let start = index
      while index < characters.count && ![",", "]", "}"].contains(characters[index]) { index += 1 }
      let token = String(characters[start..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !token.isEmpty else { throw LedgerValidationError.invalidShape }
    }

    private mutating func skipWhitespace() {
      while index < characters.count && characters[index].isWhitespace { index += 1 }
    }

    private mutating func consume(_ character: Character) -> Bool {
      guard index < characters.count, characters[index] == character else { return false }
      index += 1
      return true
    }
  }
}
