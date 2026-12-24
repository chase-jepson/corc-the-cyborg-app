import Foundation
import ProofHarness
import XCTest

@testable import MessagingPrototype

/// Sub-task 5b: provider capability probes + fixture guard.
///
/// The classification and guard logic are pure and exercised OFFLINE against a fake runner (the six
/// enumerated mutations). The real-CLI probes run version/help/schema-dump only — NO session launch,
/// NO login — under from-scratch scratch homes and absolute hash-bound paths, and carry a blocked
/// ladder (XCTSkip) when a CLI or its path env is absent. Real-CLI probes are excluded from repeat-100
/// via the gate-mode env (they still run in every x2 scheme run).
final class ProviderProbeTests: XCTestCase {
  // The execution-date values recorded in provider-contracts.md. The real-CLI probes assert the
  // live version + artifact hash equal these (plan mutation 1); a mismatch is an honest
  // execution-date discipline failure (spec line 362) requiring re-adjudication, not a flake.
  private static let recordedClaudeVersion = "2.1.238 (Claude Code)"
  private static let recordedClaudeSHA256 =
    "1c196c456373b57818ae87df84aecee96cb659448c0d6a6bbb401ac5758431b2"
  private static let recordedCodexVersion = "codex-cli 0.148.0"
  private static let recordedCodexSHA256 =
    "134063e133f0b4244fa3b251acf973d4fe4b4aeeacbdc135211bf480f59f1477"

  // MARK: - Fakes / helpers

  private func makeGuard(
    repositoryRoot: String = "/repo",
    proofHomeRoot: String = "/proof-homes",
    dailyDriverHomes: [String] = ["/daily/.claude", "/daily/.claude-work", "/daily/.codex"]
  ) -> AccountMatrixGuard {
    AccountMatrixGuard(
      repositoryRoot: repositoryRoot, proofHomeRoot: proofHomeRoot, dailyDriverHomes: dailyDriverHomes)
  }

  /// A fake runner that never spawns: it answers `--version` with `version`, `generate-json-schema`
  /// with an empty success, and anything else with `help`. It records every request it receives so a
  /// dropped isolation guard (which would let a spawn through) is detectable.
  private final class RunnerSpy: @unchecked Sendable {
    let version: String
    let help: String
    private let lock = NSLock()
    private var recorded: [RedactedProcessRequest] = []
    var requests: [RedactedProcessRequest] { lock.withLock { recorded } }
    init(version: String, help: String = "") {
      self.version = version
      self.help = help
    }
    var runner: ProviderProbe.Runner {
      { [self] request in
        lock.withLock { recorded.append(request) }
        if request.arguments.contains("--version") {
          return ProbeRunResult(terminationStatus: 0, standardOutput: version)
        }
        if request.arguments.contains("generate-json-schema") {
          return ProbeRunResult(terminationStatus: 0, standardOutput: "")
        }
        return ProbeRunResult(terminationStatus: 0, standardOutput: help)
      }
    }
  }

  /// A real, existing file to stand in for the hash artifact in offline tests.
  private func makeHashArtifact() throws -> String {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("probe-artifact-\(UUID().uuidString)")
    try Data("cli".utf8).write(to: url)
    return url.path
  }

  // MARK: - Mutation 1: version is runtime-derived, never hardcoded.

  func testProbeVersionIsRuntimeDerivedNotHardcoded() throws {
    let artifact = try makeHashArtifact()
    let spy = RunnerSpy(version: "codex-cli 9.9.9-fixture")
    let probe = ProviderProbe(
      provider: "codex", configHomeVariable: "CODEX_HOME", executablePath: "/usr/bin/true",
      hashArtifactPath: artifact, scratchHome: "/proof-homes/codex",
      guardValidator: makeGuard(), runner: spy.runner)

    let invocation = try probe.invoke(arguments: ["--version"], versionArguments: ["--version"])
    XCTAssertEqual(
      invocation.version, "codex-cli 9.9.9-fixture", "the version comes from the live invocation")
  }

  // MARK: - Mutation 2: a missing app-server method degrades, never defaults to supported.

  func testCodexCapabilityDegradesWhenMethodAbsent() {
    let present = CodexProbe.classify(methods: ["turn/steer", "turn/start", "account/rateLimits/read"])
    let steerPresent = try! XCTUnwrap(present.first { $0.surface.contains("turn/steer") })
    XCTAssertEqual(steerPresent.productionEligibility, .productionEligible)
    XCTAssertTrue(steerPresent.runtimeObserved)

    let missing = CodexProbe.classify(methods: ["turn/start"])  // no turn/steer
    let steerMissing = try! XCTUnwrap(missing.first { $0.surface.contains("turn/steer") })
    XCTAssertEqual(
      steerMissing.productionEligibility, .ineligible,
      "a missing method degrades the capability, never defaults to supported")
    XCTAssertFalse(steerMissing.runtimeObserved)
  }

  // MARK: - Mutation 3: the guard refuses an inside-repository account home.

  func testAccountMatrixGuardRefusesInsideRepositoryPath() {
    let guardValidator = makeGuard(repositoryRoot: "/repo")
    XCTAssertThrowsError(try guardValidator.validate(accountHomePath: "/repo/proof-homes/claude")) {
      XCTAssertEqual($0 as? AccountMatrixGuardViolation, .insideRepository)
    }
  }

  // MARK: - Mutation 4: the guard refuses a daily-driver home.

  func testAccountMatrixGuardRefusesDailyDriverHome() {
    let guardValidator = makeGuard(dailyDriverHomes: ["/daily/.claude", "/daily/.codex"])
    XCTAssertThrowsError(try guardValidator.validate(accountHomePath: "/daily/.claude")) {
      XCTAssertEqual($0 as? AccountMatrixGuardViolation, .dailyDriverHome)
    }
    // A subpath of a daily-driver home is also refused.
    XCTAssertThrowsError(try guardValidator.validate(accountHomePath: "/daily/.codex/sessions")) {
      XCTAssertEqual($0 as? AccountMatrixGuardViolation, .dailyDriverHome)
    }
    // Anything outside the proof-home root is refused.
    XCTAssertThrowsError(try guardValidator.validate(accountHomePath: "/somewhere/else")) {
      XCTAssertEqual($0 as? AccountMatrixGuardViolation, .outsideProofHomeRoot)
    }
    // A valid proof home under the root is accepted.
    XCTAssertNoThrow(try guardValidator.validate(accountHomePath: "/proof-homes/claude-personal"))
  }

  // MARK: - Fence: a symlink to a daily-driver home is resolved and refused.

  func testAccountMatrixGuardResolvesSymlinkToDailyDriverHome() throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("guard-symlink-\(UUID().uuidString)")
    let proofRoot = base.appendingPathComponent("proof-root")
    let dailyHome = base.appendingPathComponent("daily/.claude")
    try FileManager.default.createDirectory(at: proofRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dailyHome, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: base) }

    // A proof-home entry that is a symlink pointing at a daily-driver home.
    let symlink = proofRoot.appendingPathComponent("claude-personal")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: dailyHome)

    let guardValidator = AccountMatrixGuard(
      repositoryRoot: "/nonexistent", proofHomeRoot: proofRoot.path,
      dailyDriverHomes: [dailyHome.path])
    XCTAssertThrowsError(try guardValidator.validate(accountHomePath: symlink.path)) {
      XCTAssertEqual(
        $0 as? AccountMatrixGuardViolation, .dailyDriverHome,
        "a symlink to a daily-driver home is resolved and refused, never passed")
    }
  }

  // MARK: - Mutation 5: a probe refuses without a validated scratch config home.

  func testProbeRefusesWithoutScratchConfigHome() throws {
    let artifact = try makeHashArtifact()
    // scratchHome IS a daily-driver home -> isolation must refuse BEFORE any spawn.
    let spy = RunnerSpy(version: "x")
    let probe = ProviderProbe(
      provider: "claude", configHomeVariable: "CLAUDE_CONFIG_DIR", executablePath: "/usr/bin/true",
      hashArtifactPath: artifact, scratchHome: "/daily/.claude",
      guardValidator: makeGuard(dailyDriverHomes: ["/daily/.claude"]), runner: spy.runner)

    XCTAssertThrowsError(try probe.invoke(arguments: ["--help"], versionArguments: ["--version"])) {
      XCTAssertEqual($0 as? ProviderProbeError, .isolationRefused)
    }
    XCTAssertTrue(spy.requests.isEmpty, "a refused probe never spawns the CLI")
  }

  // MARK: - Mutation 6: a known-preview surface is labeled preview, not stable.

  func testChannelsCapabilityIsPreviewNotStable() {
    let capabilities = ClaudeProbe.classify(helpOutput: "agents hooks --include-hook-events")
    let channels = try! XCTUnwrap(capabilities.first { $0.mechanism == .commandOSControlChannel })
    XCTAssertEqual(channels.documentationStatus, .preview, "channels are documented preview (O-4)")
    XCTAssertEqual(channels.productionEligibility, .previewOnly)
    XCTAssertTrue(capabilities.allSatisfy(\.isWellFormed))
  }

  // MARK: - The labeling invariant: a preview surface cannot be production-eligible.

  func testProductionEligibleRequiresStableDocumentation() {
    let illFormed = ProviderCapability(
      provider: "claude", mechanism: .commandOSControlChannel, surface: "x",
      documentationStatus: .preview, documentationCitation: "cite",
      authenticationBoundary: "y", accountIsolationConstraint: "z",
      productionEligibility: .productionEligible, runtimeObserved: false)
    XCTAssertFalse(illFormed.isWellFormed, "a preview surface may not be labeled production-eligible")

    let noCitation = ProviderCapability(
      provider: "claude", mechanism: .providerDirect, surface: "x",
      documentationStatus: .stable, documentationCitation: "",
      authenticationBoundary: "y", accountIsolationConstraint: "z",
      productionEligibility: .productionEligible, runtimeObserved: true)
    XCTAssertFalse(noCitation.isWellFormed, "a non-undocumented status needs a citation")
  }

  // MARK: - The example fixture is well-formed and passes the guard + content scan.

  func testExampleAccountMatrixIsFictionalAndGuardClean() throws {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/account-matrix.example.json")
    let data = try Data(contentsOf: url)

    // Content scan (public FixtureGuard): no owner home paths, tokens, account identifiers, or keys.
    XCTAssertNoThrow(
      try FixtureGuard(allowedRepositoryNames: []).validate(reportData: data),
      "the example fixture carries no protected values")

    // Path policy: every fictional home validates under a matching proof-home root.
    let guardValidator = AccountMatrixGuard(
      repositoryRoot: "/repo", proofHomeRoot: "/proof-homes", dailyDriverHomes: [])
    XCTAssertNoThrow(try guardValidator.validate(matrixData: data))
  }

  // MARK: - Real-CLI probes (blocked ladder; excluded from repeat-100).

  /// Belt-and-suspenders opt-out for the real-CLI probes under the deterministic `--repeat 100` gate.
  /// The PRIMARY mechanism is the blocked ladder: the repeat gate runs in a clean env without
  /// `COMMANDOS_CLAUDE_CLI`/`COMMANDOS_CODEX_*`, so the real probes already XCTSkip. Setting
  /// `COMMANDOS_MESSAGING_REPEAT_GATE=1` forces the skip even if those CLI-path vars are still
  /// exported — so a repeat-100 run never fans out ~200 real spawns. (Documented in the evidence
  /// README and the rotation addendum; binds the integration gate.)
  private var isRepeatGate: Bool {
    ProcessInfo.processInfo.environment["COMMANDOS_MESSAGING_REPEAT_GATE"] == "1"
  }

  private func realRunner() -> ProviderProbe.Runner {
    { request in
      // Redact every absolute path in the invocation (executable, env values, path args) so the
      // recorded command and output never leak a real home path.
      var replacements: [String: String] = [request.executable: "<executable>"]
      for (name, value) in request.environment where value.hasPrefix("/") {
        replacements[value] = "<\(name)>"
      }
      for argument in request.arguments where argument.hasPrefix("/") {
        replacements[argument] = "<path>"
      }
      let runner = RedactedProcessRunner(
        allowedEnvironmentNames: Set(request.environment.keys), pathReplacements: replacements)
      let result = try runner.run(request)
      return ProbeRunResult(
        terminationStatus: result.terminationStatus, standardOutput: result.standardOutput)
    }
  }

  private func makeScratchRoot() throws -> (root: String, home: String) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-probe-\(UUID().uuidString)")
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return (root.path, home.path)
  }

  func testRealClaudeProbeRecordsCapabilitiesOrBlocks() throws {
    try XCTSkipIf(isRepeatGate, "real-CLI probe excluded from the repeat gate (runs in every x2 scheme run)")
    let env = ProcessInfo.processInfo.environment
    guard let cli = env["COMMANDOS_CLAUDE_CLI"], FileManager.default.fileExists(atPath: cli) else {
      throw XCTSkip("blocked: COMMANDOS_CLAUDE_CLI not provided or the CLI is absent")
    }
    let scratch = try makeScratchRoot()
    let probe = ProviderProbe(
      provider: "claude", configHomeVariable: "CLAUDE_CONFIG_DIR", executablePath: cli,
      scratchHome: scratch.home,
      guardValidator: AccountMatrixGuard(
        repositoryRoot: "/nonexistent", proofHomeRoot: scratch.root, dailyDriverHomes: []),
      runner: realRunner())

    let report = try ClaudeProbe(probe: probe).run()
    // Live version + artifact hash equal the recorded evidence (plan mutation 1).
    XCTAssertEqual(report.version, Self.recordedClaudeVersion)
    XCTAssertEqual(report.executableSHA256, Self.recordedClaudeSHA256)
    XCTAssertTrue(report.capabilities.allSatisfy(\.isWellFormed))
    // Help-DERIVED rows: these are runtime-observed ONLY if the live help output carried their
    // markers (`agents`, hooks) — so this would fail against empty help, unlike the prior assertions.
    let crossSession = try XCTUnwrap(report.capabilities.first { $0.mechanism == .providerDirect })
    XCTAssertTrue(
      crossSession.runtimeObserved, "cross-session messaging observed via the `agents` subcommand")
    let hooks = try XCTUnwrap(report.capabilities.first { $0.surface.contains("hooks") })
    XCTAssertTrue(hooks.runtimeObserved, "the A1-3 hook surface observed via --include-hook-events")
    XCTAssertEqual(hooks.documentationStatus, .stable)
  }

  func testRealCodexProbeRecordsCapabilitiesOrBlocks() throws {
    try XCTSkipIf(isRepeatGate, "real-CLI probe excluded from the repeat gate (runs in every x2 scheme run)")
    let env = ProcessInfo.processInfo.environment
    guard let node = env["COMMANDOS_CODEX_NODE"], FileManager.default.fileExists(atPath: node),
      let js = env["COMMANDOS_CODEX_JS"], FileManager.default.fileExists(atPath: js)
    else {
      throw XCTSkip("blocked: COMMANDOS_CODEX_NODE / COMMANDOS_CODEX_JS not provided or absent")
    }
    let scratch = try makeScratchRoot()
    let schemaDir = (scratch.root as NSString).appendingPathComponent("schema")
    try FileManager.default.createDirectory(
      atPath: schemaDir, withIntermediateDirectories: true)
    // Codex needs its Homebrew bin on PATH for `env node`; extend the guarded env for this probe.
    let probe = ProviderProbe(
      provider: "codex", configHomeVariable: "CODEX_HOME", executablePath: node,
      hashArtifactPath: js, scratchHome: scratch.home,
      guardValidator: AccountMatrixGuard(
        repositoryRoot: "/nonexistent", proofHomeRoot: scratch.root, dailyDriverHomes: []),
      runner: realRunner())

    let report = try CodexProbe(
      probe: probe, cliArgumentPrefix: [js], schemaOutputDirectory: schemaDir
    ).run()
    // Live version + artifact hash equal the recorded evidence (plan mutation 1).
    XCTAssertEqual(report.version, Self.recordedCodexVersion)
    XCTAssertEqual(report.executableSHA256, Self.recordedCodexSHA256)
    XCTAssertTrue(report.capabilities.allSatisfy(\.isWellFormed))
    // Schema-DERIVED row: turn/steer is observed only because the generated schema declared it.
    XCTAssertTrue(
      report.capabilities.contains {
        $0.surface.contains("turn/steer") && $0.runtimeObserved
          && $0.productionEligibility == .productionEligible
      }, "turn/steer is observed in the generated schema and production-eligible")
  }
}
