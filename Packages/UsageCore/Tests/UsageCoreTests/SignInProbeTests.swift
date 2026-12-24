import Darwin
import SessionAllocation
import XCTest
@testable import UsageCore

/// PP5 — one account's check end to end: a command that cannot be built never runs, and only a CLI that
/// exited on its own is read. Real-process tests use fake `/bin/sh` CLIs in a temporary folder (never
/// claude or codex), each bounded by a short time limit and a test deadline.
final class SignInProbeTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("SignInProbeTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  // MARK: Fakes

  /// A fake CLI: a `/bin/sh` script in the test folder.
  private func fakeCLI(_ name: String, _ body: String) throws -> String {
    let url = folder.appendingPathComponent(name)
    try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: url)
    guard chmod(url.path, 0o755) == 0 else { throw POSIXError(.EPERM) }
    return url.path
  }

  /// A Codex home folder, empty: with the file store a home is checked whether or not it holds the
  /// sign-in file (R16).
  private func codexHome() throws -> String {
    let home = folder.appendingPathComponent("codex-home", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return home.path
  }

  /// The real store reader, on the account's own `config.toml` only: no system layer, no managed
  /// preferences — so this Mac's own Codex setup never decides a test.
  private static func storeInHomeOnly(_ home: String) -> CodexCredentialStore {
    CodexCredentialStore.read(
      codexHome: home,
      readFile: { $0.hasPrefix(home + "/") ? CodexCredentialStore.readConfig(atPath: $0) : .missing },
      hasManagedPreferences: { false })
  }

  private func codexProbe(
    _ executablePath: String, home: String, base: [String: String] = ["PATH": "/usr/bin:/bin"],
    timeout: TimeInterval = 5
  ) -> SignInProbe {
    SignInProbe.make(
      subscription: .codexPersonal, executablePath: executablePath, configHome: home, claudeDefaultConfigDir: nil,
      baseEnvironment: base, removingPrefixes: [], workingDirectory: folder, timeout: timeout,
      codexCredentialStore: Self.storeInHomeOnly)
  }

  private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  /// The operation's result, or nil when it has not finished within `seconds` — then it is cancelled,
  /// which stops its child. A mutant that never stops a CLI fails here instead of hanging the suite.
  private func finishing<T: Sendable>(
    within seconds: Double, _ operation: @escaping @Sendable () async -> T
  ) async -> T? {
    await withTaskGroup(of: T?.self) { group in
      group.addTask { await operation() }
      group.addTask {
        try? await Task.sleep(for: .seconds(seconds))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }

  // MARK: Never run

  /// ⟲ A command that cannot be built (R16: this home keeps its sign-in in the keyring) never reaches the
  /// runner, and reads unknown.
  func testCheckThatCannotBeBuiltNeverRuns() async throws {
    let home = try codexHome()
    try Data(#"cli_auth_credentials_store = "keyring""#.utf8).write(to: URL(fileURLWithPath: home + "/config.toml"))
    let runner = RecordingSignInRunner(SignInRunResult(exitCode: 1, stdout: Data(), stderr: Data("Not logged in\n".utf8)))
    let signal = await codexProbe("/private/tmp/bin/codex", home: home).check(using: runner)
    XCTAssertEqual(signal, .unknown)
    XCTAssertEqual(runner.commands.count, 0)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home), ["config.toml"], "the home was written to")
  }

  /// ⟲ R16 end to end: a file-store home (no setting) without Codex's sign-in file — after `codex logout`
  /// — is checked, and Codex's "Not logged in" reads signed out. The process is told the store is the
  /// file; the fake answers only to exactly that.
  func testFileStoreHomeWithoutItsSignInFileReadsSignedOut() async throws {
    let home = try codexHome()
    try Data("model = \"gpt-6-sol\"\n".utf8).write(to: URL(fileURLWithPath: home + "/config.toml"))
    let cli = try fakeCLI(
      "signed-out-codex",
      """
      if [ "$#" = 4 ] && [ "$1 $2 $3" = 'login status -c' ] && [ "$4" = 'cli_auth_credentials_store="file"' ]; then
        echo 'Not logged in' >&2; exit 1
      fi
      echo 'wrong arguments' >&2; exit 1
      """)
    let probe = codexProbe(cli, home: home)
    let finished = await finishing(within: 5) { await probe.check(using: ProcessSignInRunner(killGrace: 0.3)) }
    XCTAssertEqual(finished, .signedOut)
  }

  /// ⟲ Stopped, never started or ended by a signal: nothing it printed counts — even "Not logged in"
  /// is unknown, never signed out.
  func testRunWithNoExitCodeReadsUnknown() throws {
    let probe = codexProbe("/private/tmp/bin/codex", home: try codexHome())
    let signedOut = Data("Not logged in\n".utf8)
    XCTAssertEqual(probe.interpret(SignInRunResult(exitCode: 1, stdout: Data(), stderr: signedOut)), .signedOut)
    XCTAssertEqual(
      probe.interpret(SignInRunResult(exitCode: nil, stdout: Data(), stderr: signedOut, wasStopped: true)), .unknown)
  }

  /// ⟲ At launch, building a check waits for the login shell (`ProcessLaunchEnvironment`). That wait
  /// happens on a thread of its own: with more checks waiting than Swift's shared pool has threads,
  /// other async work still runs before the environment arrives. The environment is released from a
  /// plain thread after 2 s, so a check that blocks the pool fails here instead of hanging.
  func testChecksWaitingForTheLoginEnvironmentDoNotStallOtherAsyncWork() async throws {
    let environment = DispatchSemaphore(value: 0)
    let probe = SignInProbe.make(
      subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp",
      claudeDefaultConfigDir: nil,
      baseEnvironment: {
        environment.wait()
        environment.signal()
        return ["PATH": "/usr/bin:/bin"]
      }(),
      removingPrefixes: [], workingDirectory: folder, directoryExists: { _ in true }, fileExists: { _ in true },
      codexCredentialStore: { _ in .file })
    let runner = RecordingSignInRunner(SignInRunResult(exitCode: 1, stdout: Data(), stderr: Data("Not logged in\n".utf8)))
    let releasedAt = LockedDate()
    Thread.detachNewThread {
      Thread.sleep(forTimeInterval: 2)
      releasedAt.set(Date())
      environment.signal()
    }
    let checks = (0..<64).map { _ in Task.detached { await probe.check(using: runner) } }
    let otherWorkRanAt = await Task.detached { Date() }.value
    for check in checks {
      let signal = await check.value
      XCTAssertEqual(signal, .signedOut)
    }
    let released = try XCTUnwrap(releasedAt.value)
    XCTAssertLessThan(otherWorkRanAt, released, "other async work waited for the login environment")
    XCTAssertEqual(runner.commands.count, 64)
  }

  // MARK: Real processes

  /// ⟲ Acceptance: a hung CLI is killed at the time limit and reaped, and the check reads unknown.
  func testHungCLIIsKilledAtTheLimit() async throws {
    let hung = try fakeCLI("hung-codex", "echo 'Not logged in' >&2\nexec /bin/sleep 30")
    let command = try codexProbe(hung, home: try codexHome(), timeout: 0.5).makeCommand()
    let start = Date()
    let finished = await finishing(within: 5) { await ProcessSignInRunner(killGrace: 0.3).run(command) }
    let result = try XCTUnwrap(finished, "the hung CLI was not stopped at its 0.5 s limit")
    XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    XCTAssertTrue(result.wasStopped)
    XCTAssertNil(result.exitCode)
    XCTAssertGreaterThan(result.processID, 0)
    XCTAssertTrue(isGone(result.processID), "the hung CLI still exists (running or zombie)")
    XCTAssertEqual(codexProbe(hung, home: try codexHome()).interpret(result), .unknown)
  }

  /// ⟲ review-pp5 LOW-4: a CLI stopped at the limit that traps SIGTERM, prints "Not logged in" and
  /// exits 1 was still stopped — its exit code says nothing, so it reads unknown, never signed out.
  func testCLIStoppedAtTheLimitThatExitsWithACodeReadsUnknown() async throws {
    // The shell's own "Terminated: 15" note about its killed `sleep` goes to /dev/null; the trap writes
    // to the real stderr (fd 3), so stderr holds exactly the one line. The probe sends the TERM itself, at
    // its time limit, so the test cannot wait for the trap: the limit is long enough for a loaded Mac to
    // reach the trap line, and a marker written right after the trap shows whether it did.
    let ready = folder.appendingPathComponent("trap-set").path
    let trapping = try fakeCLI(
      "trapping-codex",
      "exec 3>&2 2>/dev/null\ntrap 'echo \"Not logged in\" >&3; exit 1' TERM\n: > '\(ready)'\nwhile :; do /bin/sleep 0.05; done")
    let probe = codexProbe(trapping, home: try codexHome(), timeout: 2)
    let command = try probe.makeCommand()
    let finished = await finishing(within: 10) { await ProcessSignInRunner(killGrace: 3).run(command) }
    let result = try XCTUnwrap(finished, "the trapping CLI was not stopped")
    XCTAssertTrue(result.wasStopped)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: ready), "the CLI was stopped before its TERM trap was set")
    XCTAssertEqual(String(decoding: result.stderr, as: UTF8.self), "Not logged in\n", "the TERM trap did not run")
    XCTAssertNil(result.exitCode, "a stopped CLI's exit code was read")
    XCTAssertEqual(probe.interpret(result), .unknown)
    XCTAssertTrue(isGone(result.processID))
  }

  /// ⟲ Stdin closes at once: a CLI that reads its input to the end exits instead of waiting.
  func testStdinGetsItsEndAtOnce() async throws {
    let reader = try fakeCLI("reading-codex", "/bin/cat >/dev/null\necho 'Not logged in' >&2\nexit 1")
    let probe = codexProbe(reader, home: try codexHome())
    let finished = await finishing(within: 5) { await probe.check(using: ProcessSignInRunner(killGrace: 0.3)) }
    XCTAssertEqual(finished, .signedOut, "the CLI waited on an open stdin")
  }

  /// ⟲ A signal is not an exit code: a CLI killed by SIGHUP (1) after printing "Not logged in" is unknown.
  func testCLIEndedBySignalReadsUnknown() async throws {
    let hangup = try fakeCLI("hangup-codex", "echo 'Not logged in' >&2\nkill -HUP $$")
    let probe = codexProbe(hangup, home: try codexHome())
    let finished = await finishing(within: 5) { await probe.check(using: ProcessSignInRunner(killGrace: 0.3)) }
    XCTAssertEqual(finished, .unknown)
  }

  /// The real process gets the built environment: its own home, no billing name (dummy values only).
  func testTheCLISeesItsHomeAndNoBillingName() async throws {
    let home = try codexHome()
    let cli = try fakeCLI(
      "env-codex",
      """
      if [ "$CODEX_HOME" = "\(home)" ] && [ -z "${OPENAI_API_KEY+set}" ] && [ -z "${CODEX_ACCESS_TOKEN+set}" ]; then
        echo 'Logged in using ChatGPT' >&2; exit 0
      fi
      echo 'wrong environment' >&2; exit 0
      """)
    let base = ["PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "dummy-not-a-key", "CODEX_ACCESS_TOKEN": "dummy-not-a-token"]
    let probe = codexProbe(cli, home: home, base: base)
    let finished = await finishing(within: 5) { await probe.check(using: ProcessSignInRunner(killGrace: 0.3)) }
    XCTAssertEqual(finished, .signedIn)
  }

  /// A Claude check end to end, on a non-default folder that has its global config.
  func testClaudeCheckReadsAFakeCLI() async throws {
    let configDir = folder.appendingPathComponent("claude-config", isDirectory: true)
    try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: configDir.appendingPathComponent(".claude.json"))
    let cli = try fakeCLI(
      "claude", #"echo '{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}'; exit 1"#)
    let base = ["PATH": "/usr/bin:/bin", "HOME": folder.path]
    let probe = SignInProbe.make(
      subscription: .claudeWork, executablePath: cli, configHome: configDir.path,
      claudeDefaultConfigDir: "/private/tmp/not-this/.claude", baseEnvironment: base, removingPrefixes: [],
      workingDirectory: folder)
    let finished = await finishing(within: 5) { await probe.check(using: ProcessSignInRunner(killGrace: 0.3)) }
    XCTAssertEqual(finished, .signedOut)
  }
}

final class LockedDate: @unchecked Sendable {
  private let lock = NSLock()
  private var date: Date?

  var value: Date? { lock.withLock { date } }
  func set(_ date: Date) { lock.withLock { self.date = date } }
}

/// Records each command and answers every run with one result. Never starts a process.
final class RecordingSignInRunner: SignInRunning, @unchecked Sendable {
  private let lock = NSLock()
  private let result: SignInRunResult
  private var recorded: [SignInCommand] = []

  init(_ result: SignInRunResult) {
    self.result = result
  }

  var commands: [SignInCommand] { lock.withLock { recorded } }

  func run(_ command: SignInCommand) async -> SignInRunResult {
    lock.withLock { recorded.append(command) }
    return result
  }
}
