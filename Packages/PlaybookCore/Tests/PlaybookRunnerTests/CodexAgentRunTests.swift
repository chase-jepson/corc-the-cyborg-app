import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import XCTest

@_spi(AuditProbe) @testable import PlaybookRunner

/// PP8 end to end, with no Codex: an SPI-built Codex command run by `AuditAgentRun` (what a run and
/// PP9's harness use) against a fake `codex` — a `/bin/sh` script that prints PB0's real 0.157.1
/// JSONL. Every run has a short time limit; every kill is checked to land long before it.
final class CodexAgentRunTests: XCTestCase {
  private var scratch: URL!
  private var copy: URL!
  private var runFolder: URL!
  private var codexHome: URL!
  /// Each fake CLI run: tearDown ends what is left of its group (`PB2bScratch.endGroup`), after the
  /// test's own checks.
  private var ranCLIs: [ProcessStartIdentity?] = []

  override func setUpWithError() throws {
    let made = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-run-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
    // The real path (`/private/var/...`): what the kernel reports as a working folder.
    scratch = URL(fileURLWithPath: try XCTUnwrap(AuditCommandBuilder.realPath(made.path)), isDirectory: true)
    copy = scratch.appendingPathComponent("repo.worktrees/playbook-audit", isDirectory: true)
    runFolder = scratch.appendingPathComponent("runs/2026-10-01-120000-ab12", isDirectory: true)
    codexHome = scratch.appendingPathComponent("codex-home", isDirectory: true)
    for folder in [copy!, runFolder!, codexHome!] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  override func tearDownWithError() throws {
    ranCLIs.forEach { XCTAssertTrue(PB2bScratch.endGroup(of: $0), "a fake CLI's group outlived its SIGKILLs") }
    try? FileManager.default.removeItem(at: scratch)
  }

  private func url(_ name: String) -> URL { scratch.appendingPathComponent(name) }
  private func text(_ name: String) -> String { (try? String(contentsOf: url(name), encoding: .utf8)) ?? "" }
  private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

  /// The fake `codex`: reads the prompt to EOF, records what it was given, prints `first` (PB0
  /// lines), runs `mischief`, waits 1 s, touches `turn-marker`, prints `rest`, writes `report` to
  /// its `--output-last-message` file.
  private func fakeCodex(first: [Data], mischief: String = "", rest: [Data] = [], report: String? = nil) throws -> URL {
    try first.reduce(Data()) { $0 + $1 + Data([0x0A]) }.write(to: url("first.jsonl"))
    try rest.reduce(Data()) { $0 + $1 + Data([0x0A]) }.write(to: url("rest.jsonl"))
    let dir = scratch.path
    let script = """
      #!/bin/sh
      cat > '\(dir)/prompt.txt'
      printf '%s\\n' "$@" > '\(dir)/args.txt'
      env > '\(dir)/env.txt'
      pwd -P > '\(dir)/cwd.txt'
      out=""; prev=""; for a in "$@"; do [ "$prev" = "--output-last-message" ] && out="$a"; prev="$a"; done
      cat '\(dir)/first.jsonl'
      \(mischief)
      sleep 1
      touch '\(dir)/turn-marker'
      cat '\(dir)/rest.jsonl'
      \(report.map { "printf '%s' '\($0)' > \"$out\"" } ?? "")
      exit 0
      """
    let agent = url("bin/codex")
    try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(script.utf8).write(to: agent)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
    return agent
  }

  private func command(_ agent: URL, timeLimit: TimeInterval = 10) throws -> AuditCommand {
    try CodexAuditCommand.make(
      AuditCommandRequest(
        account: AgentAccount(subscription: .codexPersonal, executablePath: agent.path, configHome: codexHome.path),
        defaultClaudeConfigHome: nil, reportedVersion: "codex-cli 0.157.1", model: "gpt-6-sol",
        launchDirectory: copy, prompt: Data("PROMPT-5d2a: audit this copy".utf8), timeLimit: timeLimit,
        baseEnvironment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "dummy", "CLAUDECODE": "1"],
        environmentTag: UUID().uuidString,
        reportFile: runFolder.appendingPathComponent(CodexAuditCommand.reportFileName), copyFolder: copy))
  }

  /// Runs `command` as a run does, collecting what the tree watch recorded.
  private func run(_ command: AuditCommand) async -> (AgentRunResult, [ProcessStartIdentity], TimeInterval) {
    final class Recorded: @unchecked Sendable {
      let lock = NSLock()
      var descendants: [ProcessStartIdentity] = []
    }
    let recorded = Recorded()
    let start = Date()
    let result = await AuditAgentRun.run(
      command, process: BoundedProcess(), control: BoundedProcessControl(), logLimit: 1 << 20, didStart: { _ in },
      didRecordDescendants: { found in recorded.lock.withLock { recorded.descendants += found } })
    ranCLIs.append(result.identity)
    return (result, recorded.lock.withLock { recorded.descendants }, Date().timeIntervalSince(start))
  }

  // MARK: - A clean run

  /// ⟲ A clean fake run: the pinned argv, the A10 environment, the copy as working folder and the
  /// prompt on stdin reach it; PB0's no-op stream passes; the report comes from its file.
  func testACleanFakeRunGetsWhatTheCommandSaysAndReportsFromItsFile() async throws {
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let agent = try fakeCodex(first: Array(lines.prefix(2)), rest: Array(lines.dropFirst(2)), report: "FILE REPORT")
    let command = try command(agent)

    let (result, _, _) = await run(command)

    XCTAssertNil(result.violation, "\(String(describing: result.violation?.message))")
    XCTAssertNil(result.stop)
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(result.result?.report, "FILE REPORT")
    XCTAssertEqual(AgentVerdict.end(of: result, stopReason: nil), .report(try XCTUnwrap(result.result)))
    XCTAssertEqual(text("prompt.txt"), "PROMPT-5d2a: audit this copy")
    XCTAssertEqual(text("args.txt").split(separator: "\n").map(String.init), command.arguments)
    XCTAssertEqual(text("cwd.txt").trimmingCharacters(in: .newlines), copy.path)
    let environment = Set(text("env.txt").split(separator: "\n").map(String.init))
    XCTAssertTrue(environment.contains("CODEX_HOME=\(codexHome.path)"))
    XCTAssertTrue(environment.contains("COMMANDOS_AGENT_SESSION=1"))
    let strippedNames = ["OPENAI_API_KEY", "CLAUDECODE"]
    XCTAssertFalse(environment.contains { line in strippedNames.contains { line.hasPrefix($0 + "=") } })
    XCTAssertEqual(String(decoding: result.log, as: UTF8.self).split(separator: "\n").count, lines.count)
  }

  // MARK: - Stream kills

  /// ⟲ A turned-off tool's item is a breach killed on its line — before the fake's "turn" (the
  /// marker it would touch 1 s later) and long before the 10 s limit.
  func testABannedItemIsKilledBeforeTheTurn() async throws {
    let started = try CodexEvidence.line(["type": "item.started", "item": ["id": "item_0", "type": "mcp_tool_call"]])
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let agent = try fakeCodex(first: [lines[0], lines[1], started], mischief: "sleep 30")
    let (result, _, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? CodexStreamViolation, .bannedItem("mcp_tool_call"))
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
    XCTAssertLessThan(elapsed, 5)
    XCTAssertFalse(exists("turn-marker"), "the fake reached its turn")
    guard case .ended(let outcome) = AgentVerdict.end(of: result, stopReason: nil) else { return XCTFail() }
    XCTAssertTrue(outcome.isFenceBreach)
  }

  /// ⟲ PB0 X6's stream — the "unrecognized configuration setting" error comes before
  /// `turn.started` — is killed there, as a failed run, before any turn.
  func testAPinFailureIsKilledBeforeTheTurn() async throws {
    let agent = try fakeCodex(first: try CodexEvidence.lines("v6-trust-flag-refused.jsonl"), mischief: "sleep 30")
    let (result, _, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? CodexStreamViolation, .unrecognizedSetting)
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertLessThan(elapsed, 5)
    XCTAssertFalse(exists("turn-marker"))
    guard case .ended(let outcome) = AgentVerdict.end(of: result, stopReason: nil) else { return XCTFail() }
    XCTAssertFalse(outcome.isFenceBreach)
  }

  // MARK: - Process rules

  /// ⟲ The CLI's own binary started again as `app-server` (a built fake `codex` that forks and
  /// execs itself so, as Codex's own servers would start) is killed with the whole tree as a breach,
  /// and none of it outlives the run.
  func testTheCLIsOwnAppServerInTheTreeIsKilled() async throws {
    let agent = url("bin/codex")
    try await compile(
      """
      #include <stdio.h>
      #include <string.h>
      #include <unistd.h>
      int main(int argc, char **argv) {
        if (argc > 1 && strcmp(argv[1], "app-server") == 0) { sleep(30); return 0; }
        char buffer[4096];
        while (read(0, buffer, sizeof buffer) > 0) {}
        printf("{\\"type\\":\\"thread.started\\",\\"thread_id\\":\\"t\\"}\\n{\\"type\\":\\"turn.started\\"}\\n");
        fflush(stdout);
        if (fork() == 0) { execl(argv[0], argv[0], "app-server", (char *)0); _exit(127); }
        sleep(30);
        return 0;
      }
      """, to: agent)

    let (result, descendants, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? AuditProcessViolation, .bannedProcess("\(agent.path) app-server"))
    XCTAssertEqual(result.violation?.isFenceBreach, true)
    XCTAssertEqual(result.stop, .killRequested)
    XCTAssertLessThan(elapsed, 5)
    await assertNothingOutlivedTheRun(descendants)
  }

  /// ⟲ A process from a turned-off tool's folder (a built helper under `Computer Use/`) is killed.
  func testABannedExecutableInTheTreeIsKilled() async throws {
    let helper = url("Computer Use/helper")
    try await compile("#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n", to: helper)
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let agent = try fakeCodex(first: [lines[0], lines[1]], mischief: "'\(helper.path)' & sleep 30")

    let (result, _, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? AuditProcessViolation, .bannedProcess(helper.path))
    XCTAssertEqual(result.stop, .killRequested)
    XCTAssertLessThan(elapsed, 5)
  }

  /// ⟲ A child first seen as a shell that execs a banned helper 0.3 s later (as Codex's
  /// `sandbox-exec` wrapper execs the real command in the same pid) is caught by the re-check,
  /// long before the 10 s limit.
  func testAChildThatExecsABannedBinaryAfterItWasRecordedIsKilled() async throws {
    let helper = url("Computer Use/helper")
    try await compile("#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n", to: helper)
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let agent = try fakeCodex(
      first: [lines[0], lines[1]], mischief: "( sleep 0.3; exec '\(helper.path)' ) & sleep 30")

    let (result, _, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? AuditProcessViolation, .bannedProcess(helper.path))
    XCTAssertEqual(result.stop, .killRequested)
    XCTAssertLessThan(elapsed, 5)
  }

  /// ⟲ Review F1, the lock's backstop: code mode's host in the tree (a built helper where PP9 saw it,
  /// `<Caskroom>/codex/0.157.1/bin/codex-code-mode-host`) means the locked tool list did not hold. It
  /// is killed with the run, as a fence breach, and none of the tree outlives the run.
  func testCodeModesHostInTheTreeIsKilledAsABreach() async throws {
    let host = url("Caskroom/codex/0.157.1/bin/codex-code-mode-host")
    try await compile("#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n", to: host)
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let agent = try fakeCodex(first: [lines[0], lines[1]], mischief: "'\(host.path)' & sleep 30")

    let (result, descendants, elapsed) = await run(try command(agent))

    XCTAssertEqual(result.violation as? AuditProcessViolation, .bannedProcess(host.path))
    XCTAssertEqual(result.violation?.isFenceBreach, true)
    XCTAssertEqual(result.stop, .killRequested)
    XCTAssertLessThan(elapsed, 5)
    await assertNothingOutlivedTheRun(descendants)
  }

  /// ⟲ A root whose working folder is not the one its rules name is killed before it runs a single
  /// instruction: the fake never records its prompt.
  func testARootOutsideTheCopyIsKilledBeforeItRuns() async throws {
    let lines = try CodexEvidence.lines("v4-noop.jsonl")
    let built = try command(try fakeCodex(first: lines))
    guard case .codexEvents(let expectation) = built.attestation else { return XCTFail("no event watch") }
    let elsewhere = AuditProcessRules(
      workingDirectory: scratch.path, bannedExecutableParts: expectation.processRules.bannedExecutableParts,
      bannedSubcommands: expectation.processRules.bannedSubcommands)
    let command = AuditCommand(
      provider: .codex, executableURL: built.executableURL, arguments: built.arguments, environment: built.environment,
      workingDirectory: built.workingDirectory, prompt: built.prompt, timeLimit: built.timeLimit,
      attestation: .codexEvents(CodexEventExpectation(reportFile: expectation.reportFile, processRules: elsewhere)))

    let (result, _, elapsed) = await run(command)

    XCTAssertEqual(result.violation as? AuditProcessViolation, .workingDirectory(copy.path))
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
    XCTAssertLessThan(elapsed, 5)
    XCTAssertFalse(exists("prompt.txt"), "the root ran")
  }

  /// The SPI-built command's rules name the copy and the account's plugins folder.
  func testTheCommandsRulesNameTheCopyAndThePluginsFolder() throws {
    guard case .codexEvents(let expectation) = try command(try fakeCodex(first: [])).attestation else {
      return XCTFail("no event watch")
    }
    XCTAssertEqual(expectation.processRules.workingDirectory, copy.path)
    XCTAssertEqual(
      expectation.processRules.bannedExecutableParts, CodexAuditCommand.bannedExecutableParts + [codexHome.path + "/plugins/"])
    XCTAssertEqual(expectation.processRules.bannedSubcommands, ["app-server", "remote-control", "mcp-server"])
  }

  // MARK: - The gate (PP8 #8)

  /// ⟲ While Codex is off, a run's version check refuses a Codex account before it starts anything —
  /// not even `codex --version`, which writes to the account's home (PP0 item 4).
  func testTheVersionCheckRefusesCodexWhileOffAndRunsNothing() async throws {
    let agent = url("bin/codex")
    try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\ntouch '\(url("ran").path)'\necho 'codex-cli 0.157.1'\n".utf8).write(to: agent)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: PlaybookDataFolder(dataFolder: url("CommandOS"))))
    defer { lock.release() }
    let launch = ProcessLaunchEnvironment(base: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
    let steps = LivePlaybookRunSteps(
      environment: PlaybookRunEnvironment(
        lock: lock, copies: GitPlaybookCopies(launchEnvironment: launch), launchEnvironment: launch,
        accounts: [AgentAccount(subscription: .codexPersonal, executablePath: agent.path, configHome: codexHome.path)],
        defaultClaudeConfigHome: nil),
      request: PlaybookRunRequest(
        key: PlaybookKey(repository: scratch.path, projectSubpath: "", id: "audit"), project: scratch, trigger: .runNow,
        slot: nil, dayKey: "2026-10-01"),
      decide: { _, _ in .run(account: .codexPersonal, model: "gpt-6-sol") })

    do {
      _ = try await steps.checkCLI(account: .codexPersonal, model: "gpt-6-sol")
      XCTFail("the version check ran for Codex")
    } catch {
      XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
    }
    XCTAssertFalse(exists("ran"), "the Codex CLI was started")
  }

  private struct HelperNotBuilt: Error {
    let why: String
  }

  /// Where the helper's tools are found.
  static let developerDirectoryTool = "/usr/bin/xcode-select"
  static let toolFinder = "/usr/bin/xcrun"

  /// A native helper built for the test (a copied system binary is killed at exec). Review LOW-7:
  /// `xcode-select -p` first (it never opens the tools-install dialog), then `xcrun -f cc`, then the
  /// compile — each under a hard time limit — and the test FAILS, never skips, when any step does:
  /// the process-rule tests must not go quietly green on a Mac without developer tools.
  private func compile(_ source: String, to binary: URL) async throws {
    func fail(_ why: String) -> HelperNotBuilt {
      XCTFail("the test helper could not be built: \(why)")
      return HelperNotBuilt(why: why)
    }
    guard await runTool(Self.developerDirectoryTool, ["-p"], timeout: 10).status == 0 else {
      throw fail("no developer tools (xcode-select -p)")
    }
    let probe = await runTool(Self.toolFinder, ["-f", "cc"], timeout: 30)
    let compiler = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard probe.status == 0, compiler.hasPrefix("/") else { throw fail("xcrun -f cc found no compiler") }
    try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    let file = url("\(UUID().uuidString.prefix(8)).c")
    try Data(source.utf8).write(to: file)
    guard await runTool(compiler, ["-o", binary.path, file.path], timeout: 60).status == 0 else {
      throw fail("cc failed")
    }
  }

  /// Runs a tool with a hard time limit (its whole tree is killed at it): its exit status, or nil
  /// when it did not exit on its own, and its stdout.
  private func runTool(_ path: String, _ arguments: [String], timeout: TimeInterval) async
    -> (status: Int32?, stdout: String)
  {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: path), arguments: arguments, environment: ProcessInfo.processInfo.environment,
      workingDirectory: scratch, standardInput: Data(), inputEnd: .afterInput, timeout: timeout, killGrace: 0.5,
      stdoutLimit: 64 * 1_024, stderrLimit: 64 * 1_024)
    let result = await BoundedProcess().run(spec)
    guard case .exited(let status)? = result.termination, result.stop == nil else { return (nil, "") }
    return (status, String(decoding: result.stdout, as: UTF8.self))
  }

  private static func isZombie(_ pid: Int32) -> Bool {
    RunProcessReaper.info(of: pid)?.pbi_status == UInt32(SZOMB)
  }

  /// The tree watch recorded the run's tree, and none of it outlives the run: each process is gone,
  /// or has exited and waits to be reaped, within 5 s (the SIGKILLs are sent before the run returns;
  /// the wait covers a loaded Mac). One still running then fails the test and is killed here, while
  /// its start time still matches, so a failing run leaves nothing behind.
  private func assertNothingOutlivedTheRun(
    _ descendants: [ProcessStartIdentity], file: StaticString = #filePath, line: UInt = #line
  ) async {
    XCTAssertFalse(descendants.isEmpty, "the tree watch recorded nothing", file: file, line: line)
    func running() -> [ProcessStartIdentity] { descendants.filter { $0.isStillPresent && !Self.isZombie($0.pid) } }
    let deadline = Date().addingTimeInterval(5)
    while !running().isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    let outlived = running()
    XCTAssertEqual(outlived.map(\.pid), [], "a process outlived the run", file: file, line: line)
    outlived.forEach { kill($0.pid, SIGKILL) }
  }
}
