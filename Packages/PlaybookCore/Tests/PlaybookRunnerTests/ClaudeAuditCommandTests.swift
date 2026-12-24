import CommandOSShell
import OrchestrationCore
import PlaybookRunner
import SessionAllocation
import XCTest

/// PB2a issue 2 (plan §3.4, A2, A3, C6, O3, O6): the pinned Claude argv.
final class ClaudeAuditCommandTests: XCTestCase {
  private let claude = "/private/tmp/commandos-test/bin/claude"
  private let defaultHome = "/private/tmp/commandos-test/home/.claude"
  private let copy = URL(fileURLWithPath: "/private/tmp/commandos-test/repo.worktrees/playbook-security")
  private let prompt = Data("Audit this copy.".utf8)
  private let tag = "6F1C2B3A-4D5E-4F60-8A9B-0C1D2E3F4A5B"

  private func request(
    version: String = "2.1.286 (Claude Code)", model: String = "sonnet", provider: Provider = .claude,
    executable: String? = nil, launchDirectory: URL? = nil, prompt: Data? = nil, timeLimit: TimeInterval = 1_800
  ) -> AuditCommandRequest {
    AuditCommandRequest(
      account: AgentAccount(
        subscription: Subscription(provider: provider, workspace: .personal),
        executablePath: executable ?? claude, configHome: defaultHome),
      defaultClaudeConfigHome: defaultHome, reportedVersion: version, model: model,
      launchDirectory: launchDirectory ?? copy, prompt: prompt ?? self.prompt, timeLimit: timeLimit,
      baseEnvironment: ["HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin:/bin"],
      environmentTag: tag)
  }

  private func make(_ request: AuditCommandRequest) throws -> AuditCommand {
    try AuditCommandBuilder.make(request, directoryExists: { _ in true }, realPath: { $0 })
  }

  private func refusal(_ request: AuditCommandRequest) -> AuditCommandError? {
    do {
      _ = try AuditCommandBuilder.make(request, directoryExists: { _ in true }, realPath: { $0 })
      return nil
    } catch {
      return error
    }
  }

  /// ⟲ The argv is exactly PB0's pinned argv (evidence §Pinned argv), with the model and the turn cap.
  func testTheArgvIsExactlyThePinnedPB0Argv() throws {
    let command = try make(request(model: "haiku"))

    XCTAssertEqual(command.executableURL.path, claude)
    XCTAssertEqual(command.arguments, [
      "-p", "--output-format", "stream-json", "--verbose", "--model", "haiku", "--tools", "Read,Grep,Glob",
      "--permission-mode", "dontAsk", "--strict-mcp-config", "--no-chrome", "--no-session-persistence",
      "--restricted", "--settings",
      #"{"disableAllHooks":true,"autoMemoryEnabled":false,"autoDreamEnabled":false}"#,
      "--max-turns", "300",
    ])
  }

  /// Nothing that widens the fence is ever on the command line.
  func testNoFlagThatWidensTheFenceIsEverPassed() throws {
    let arguments = try make(request()).arguments
    let banned = [
      "--dangerously-skip-permissions", "--allow-dangerously-skip-permissions", "--add-dir", "--mcp-config",
      "--plugin-dir", "--allowedTools", "--allowed-tools", "--permission-prompt-tool", "--resume", "--continue",
      "--fork-session", "--session-id", "--ide", "--setting-sources", "bypassPermissions", "acceptEdits",
    ]
    for flag in banned {
      XCTAssertFalse(arguments.contains(flag), flag)
    }
    XCTAssertEqual(arguments.filter { $0.hasPrefix("--permission-mode") }.count, 1)
  }

  /// ⟲ O3: Claude drops a schema-invalid settings object SILENTLY (PB0 C4b), so the constant must
  /// decode to exactly three keys, each a real JSON boolean with the proved value.
  func testTheSettingsConstantDecodesToThreeRealBooleans() throws {
    let object = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(ClaudeAuditCommand.settings.utf8)) as? [String: Any])
    XCTAssertEqual(Set(object.keys), ["disableAllHooks", "autoMemoryEnabled", "autoDreamEnabled"])
    for key in object.keys {
      let value = try XCTUnwrap(object[key] as? NSNumber, key)
      XCTAssertTrue(CFGetTypeID(value) == CFBooleanGetTypeID(), "\(key) is not a JSON boolean")
    }
    XCTAssertEqual(object["disableAllHooks"] as? Bool, true)
    XCTAssertEqual(object["autoMemoryEnabled"] as? Bool, false)
    XCTAssertEqual(object["autoDreamEnabled"] as? Bool, false)
  }

  /// ⟲ C6: a patch inside the pinned minor runs (the init check still gates it); a new minor, a new
  /// major, or a version that does not read as x.y.z refuses.
  func testOnlyAPinnedMinorVersionRuns() throws {
    XCTAssertNoThrow(try make(request(version: "2.1.286 (Claude Code)")))
    XCTAssertNoThrow(try make(request(version: "2.1.999 (Claude Code)")))
    XCTAssertNoThrow(try make(request(version: "2.1.0")))
    XCTAssertEqual(refusal(request(version: "2.2.0 (Claude Code)")), .versionNotPinned(.claude, "2.2.0"))
    XCTAssertEqual(refusal(request(version: "3.1.0 (Claude Code)")), .versionNotPinned(.claude, "3.1.0"))
    XCTAssertEqual(refusal(request(version: "2.0.99")), .versionNotPinned(.claude, "2.0.99"))
    for unreadable in ["", "Claude Code", "2.1", "2.1.286-beta", "v2.1.286", "2.1.x"] {
      XCTAssertEqual(refusal(request(version: unreadable)), .unreadableVersion(unreadable), unreadable)
    }
    XCTAssertEqual(
      AuditCommandError.versionNotPinned(.claude, "2.2.0").message,
      "Corc has not verified claude 2.2.0 for audits")
  }

  /// ⟲ The model is one argv slot: a value that Claude would read as a flag never gets there.
  func testAModelThatIsNotAPlainNameIsRefused() throws {
    for model in ["--dangerously-skip-permissions", "-p", "", "default", "son net", "sonnet;rm", "a/b", "ü"] {
      XCTAssertEqual(refusal(request(model: model)), .invalidModel(model), model)
    }
    XCTAssertEqual(refusal(request(model: String(repeating: "a", count: 65))), .invalidModel(String(repeating: "a", count: 65)))
    for model in ["sonnet", "claude-sonnet-5-5", "claude-haiku-4-5-20251001", "opus[1m]", "a"] {
      XCTAssertNoThrow(try make(request(model: model)), model)
    }
  }

  /// The prompt goes on stdin, then EOF; it is never in argv, where `ps` would show it.
  func testThePromptGoesOnStdinThenEOFNeverInArgv() throws {
    let secret = Data("PROMPT-TOKEN-7f3a".utf8)
    let command = try make(request(prompt: secret, timeLimit: 600))
    XCTAssertFalse(command.arguments.contains { $0.contains("PROMPT-TOKEN-7f3a") })
    let spec = command.processSpec
    XCTAssertEqual(spec.standardInput, secret)
    XCTAssertEqual(spec.inputEnd, .afterInput)
    XCTAssertEqual(spec.timeout, 600)
    XCTAssertEqual(spec.workingDirectory, copy)
    XCTAssertEqual(spec.environment, command.environment)
  }

  /// ⟲ PP3 #3 (A4): the audit CLI starts with its run's tag, so the launch sweep can find its
  /// descendants by it after a crash.
  func testTheCommandCarriesTheRunsEnvironmentTag() throws {
    let command = try make(request())
    XCTAssertEqual(command.environment[AuditEnvironment.runTagVariable], tag)
    XCTAssertEqual(AuditEnvironment.runTagVariable, "COMMANDOS_AUDIT_RUN")
  }

  /// ⟲ D12/O5: Codex audits stay off — no Codex command is ever built.
  func testCodexAuditsAreOff() {
    XCTAssertEqual(refusal(request(provider: .codex)), .providerOff(.codex))
  }

  func testRelativePathsAndEmptyInputsAreRefused() {
    XCTAssertEqual(refusal(request(executable: "claude")), .executableNotAbsolute("claude"))
    XCTAssertEqual(
      refusal(request(launchDirectory: URL(string: "relative/copy")!)), .launchDirectoryNotAbsolute("relative/copy"))
    XCTAssertEqual(refusal(request(prompt: Data())), .emptyPrompt)
    XCTAssertEqual(refusal(request(timeLimit: 0)), .invalidTimeLimit)
    XCTAssertEqual(refusal(request(timeLimit: .infinity)), .invalidTimeLimit)
  }

  func testAMissingConfigHomeIsRefused() {
    XCTAssertThrowsError(
      try AuditCommandBuilder.make(request(), directoryExists: { _ in false }, realPath: { $0 })
    ) { error in
      XCTAssertEqual(error as? AuditCommandError, .configHomeMissing(defaultHome))
    }
  }

  /// The command carries the init expectation the watcher checks: the requested model, the three
  /// tools, the pinned minors.
  func testTheCommandCarriesTheInitExpectation() throws {
    let command = try make(request(model: "haiku"))
    XCTAssertEqual(
      command.attestation,
      .claudeInit(
        ClaudeInitExpectation(
          model: "haiku", tools: ["Read", "Grep", "Glob"], pinnedMinorVersions: [AuditCLIMinorVersion(major: 2, minor: 1)],
          workingDirectory: copy.path)))
  }

  /// ⟲ LOW-4: the command works in, sets PWD to, and expects Claude to report the launch folder as
  /// `realpath` spells it — the `--restricted` root. A folder that does not exist is refused.
  func testTheCanonicalLaunchFolderIsUsedEverywhere() throws {
    let canonical = "/private/tmp/commandos-test/Canonical/playbook-security"
    let command = try AuditCommandBuilder.make(
      request(), directoryExists: { _ in true }, realPath: { $0 == self.copy.path ? canonical : nil })
    XCTAssertEqual(command.workingDirectory.path, canonical)
    XCTAssertEqual(command.environment["PWD"], canonical)
    guard case .claudeInit(let expectation) = command.attestation else { return XCTFail("no init check") }
    XCTAssertEqual(expectation.workingDirectory, canonical)

    XCTAssertThrowsError(
      try AuditCommandBuilder.make(request(), directoryExists: { _ in true }, realPath: { _ in nil })
    ) { error in
      XCTAssertEqual(error as? AuditCommandError, .launchDirectoryMissing(copy.path))
    }
  }

  /// The real `realpath`: a `/tmp` spelling becomes `/private/tmp`, as Claude reports it (live,
  /// 2026-09-30: a `/tmp`, wrong-case spelling came back as the canonical folder).
  func testTheDefaultRealPathResolvesTheTmpLink() throws {
    let name = "commandos-test-pb2a-\(UUID().uuidString.prefix(8))"
    let real = URL(fileURLWithPath: "/private/tmp/\(name)")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: real) }
    XCTAssertEqual(AuditCommandBuilder.realPath("/tmp/\(name)"), real.path)
    XCTAssertNil(AuditCommandBuilder.realPath("/private/tmp/\(name)/missing"))
  }
}
