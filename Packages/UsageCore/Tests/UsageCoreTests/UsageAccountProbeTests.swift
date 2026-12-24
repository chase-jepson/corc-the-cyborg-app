import SessionAllocation
import XCTest
@testable import UsageCore

/// S2.1/S2.2 — one account from the toolchain becomes the right probe: Claude accounts get the
/// `get_usage` command, Codex accounts a fresh `app-server --stdio`, each with its own config home, and
/// the caller's extra launch-rule prefixes (`AgentLaunchResolver`'s) are stripped as well (A2).
final class UsageAccountProbeTests: XCTestCase {
  private let workingDirectory = URL(fileURLWithPath: "/private/tmp/usage-probe")
  private let defaultDir = "/private/tmp/home/.claude"
  private let baseEnvironment = [
    "PATH": "/usr/bin:/bin", "HOME": "/private/tmp/home",
    "CLAUDECODE": "1", "GIT_DIR": "/private/tmp/repo/.git",
    "VSCODE_PID": "42", "TERM_PROGRAM": "vscode", "CODEX_THREAD_ID": "t-1",
  ]

  private func command(
    _ subscription: Subscription, executablePath: String = "/private/tmp/bin/cli", configHome: String,
    removingPrefixes: [String] = []
  ) throws -> ProbeCommand {
    let base = baseEnvironment
    let probe = UsageAccountProbe.make(
      subscription: subscription, executablePath: executablePath, configHome: configHome,
      claudeDefaultConfigDir: defaultDir, baseEnvironment: base, removingPrefixes: removingPrefixes,
      workingDirectory: workingDirectory, directoryExists: { _ in true })
    XCTAssertEqual(probe.subscription, subscription)
    return try probe.makeCommand()
  }

  /// ⟲ A Claude account is probed with `get_usage` over its own config folder.
  func testClaudeAccountGetsTheGetUsageProbeForItsFolder() throws {
    let command = try command(.claudeWork, executablePath: "/private/tmp/bin/claude", configHome: "/private/tmp/cw")
    XCTAssertEqual(command.executableURL.path, "/private/tmp/bin/claude")
    XCTAssertEqual(command.arguments, ClaudeUsageProbeCommand.arguments)
    XCTAssertEqual(command.environment["CLAUDE_CONFIG_DIR"], "/private/tmp/cw")
    XCTAssertNil(command.environment["CODEX_HOME"])
    XCTAssertEqual(command.workingDirectory, workingDirectory)
  }

  /// ⟲ The default ~/.claude account keeps the no-`CLAUDE_CONFIG_DIR` rule through this path too.
  func testDefaultClaudeFolderStillGetsNoConfigDirVariable() throws {
    let command = try command(.claudePersonal, configHome: defaultDir)
    XCTAssertNil(command.environment["CLAUDE_CONFIG_DIR"])
  }

  /// ⟲ A Codex account is probed with a fresh `app-server --stdio` over its own `CODEX_HOME` (A6).
  func testCodexAccountGetsAFreshAppServerForItsHome() throws {
    let command = try command(.codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp")
    XCTAssertEqual(command.executableURL.path, "/private/tmp/bin/codex")
    XCTAssertEqual(command.arguments, CodexUsageProbeCommand.arguments)
    XCTAssertEqual(command.environment["CODEX_HOME"], "/private/tmp/xp")
    XCTAssertNil(command.environment["CLAUDE_CONFIG_DIR"])
  }

  /// ⟲ A2 via the launch rules: the caller's prefixes go too, on top of UsageCore's own strip.
  func testCallerPrefixesAreStrippedAsWell() throws {
    let env = try command(
      .codexPersonal, configHome: "/private/tmp/xp", removingPrefixes: ["VSCODE_", "TERM_PROGRAM", "CODEX_THREAD_ID"]
    ).environment
    XCTAssertEqual(Set(env.keys), ["PATH", "HOME", "CODEX_HOME"])
  }

  /// ⟲ PP2a (G5): no API key, auth token or base URL reaches a probe of either provider, even when the
  /// caller strips nothing. With one, the CLI could bill API credit or answer for another endpoint.
  func testNoBillingVariableReachesAProbe() throws {
    let billing = [
      "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
      "OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CLAUDE_CODE_USE_BEDROCK",
    ]
    let base = baseEnvironment.merging(billing.map { ($0, "dummy-not-a-key") }) { kept, _ in kept }
    let accounts: [(Subscription, String)] = [(.claudeWork, "/private/tmp/cw"), (.codexPersonal, "/private/tmp/xp")]
    for (subscription, configHome) in accounts {
      let env = try UsageAccountProbe.make(
        subscription: subscription, executablePath: "/private/tmp/bin/cli", configHome: configHome,
        claudeDefaultConfigDir: defaultDir, baseEnvironment: base, removingPrefixes: [],
        workingDirectory: workingDirectory, directoryExists: { _ in true }
      ).makeCommand().environment
      for name in billing {
        XCTAssertNil(env[name], "\(subscription) \(name)")
      }
      XCTAssertEqual(env["PATH"], "/usr/bin:/bin")
    }
  }

  /// ⟲ PP2a strips names, not the `ANTHROPIC_` family: a name that neither bills nor reroutes (a model
  /// pick) still reaches the probe, beside a billing name that does not.
  func testANonBillingAnthropicNameStillReachesAProbe() throws {
    let base = baseEnvironment.merging(
      ["ANTHROPIC_MODEL": "dummy-model", "ANTHROPIC_API_KEY": "dummy-not-a-key"]) { kept, _ in kept }
    let accounts: [(Subscription, String)] = [(.claudeWork, "/private/tmp/cw"), (.codexPersonal, "/private/tmp/xp")]
    for (subscription, configHome) in accounts {
      let env = try UsageAccountProbe.make(
        subscription: subscription, executablePath: "/private/tmp/bin/cli", configHome: configHome,
        claudeDefaultConfigDir: defaultDir, baseEnvironment: base, removingPrefixes: [],
        workingDirectory: workingDirectory, directoryExists: { _ in true }
      ).makeCommand().environment
      XCTAssertEqual(env["ANTHROPIC_MODEL"], "dummy-model", "\(subscription)")
      XCTAssertNil(env["ANTHROPIC_API_KEY"], "\(subscription)")
    }
  }

  /// ⟲ The app builds its probes at launch, while its login environment may still be resolving (a
  /// read then waits for the login shell). So a probe reads the base environment only when its command
  /// is built — once per build, the current value each time — never when the probe is made.
  func testTheBaseEnvironmentIsReadWhenTheCommandIsBuiltNotWhenTheProbeIsMade() throws {
    let accounts: [(Subscription, String)] = [(.claudeWork, "/private/tmp/cw"), (.codexPersonal, "/private/tmp/xp")]
    for (subscription, configHome) in accounts {
      let source = CountingEnvironment(baseEnvironment)
      let probe = UsageAccountProbe.make(
        subscription: subscription, executablePath: "/private/tmp/bin/cli", configHome: configHome,
        claudeDefaultConfigDir: defaultDir, baseEnvironment: source.read(), removingPrefixes: [],
        workingDirectory: workingDirectory, directoryExists: { _ in true })
      XCTAssertEqual(source.reads, 0, "\(subscription): read when the probe was made")

      source.set(["PATH": "/private/tmp/later/bin"])
      let env = try probe.makeCommand().environment

      XCTAssertEqual(source.reads, 1, "\(subscription)")
      XCTAssertEqual(env["PATH"], "/private/tmp/later/bin", "\(subscription): an old copy was used")
    }
  }

  /// ⟲ Review L2: a probe builds its command on a thread of its own, never the shared pool's: building
  /// it reads the login environment, which at launch waits for the login shell (up to its deadline).
  /// More probes than the pool has threads wait on it, and a task started after them still runs at
  /// once. Each probe then runs with the command it built.
  func testProbesWaitingForTheLoginEnvironmentDoNotStallOtherAsyncWork() throws {
    let gate = EnvironmentGate(baseEnvironment)
    defer { gate.open() }  // never leave probes blocked after the test
    let probe = UsageAccountProbe.make(
      subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp",
      claudeDefaultConfigDir: defaultDir, baseEnvironment: gate.read(), removingPrefixes: [],
      workingDirectory: workingDirectory, directoryExists: { _ in true })
    let runner = CountingRunner()
    let probes = (ProcessInfo.processInfo.activeProcessorCount + 1) * 2
    let finished = DispatchSemaphore(value: 0)
    for _ in 0..<probes {
      Task.detached {
        _ = await probe.probe(using: runner, now: { Date() })
        finished.signal()
      }
    }
    let other = DispatchSemaphore(value: 0)

    Task.detached { other.signal() }

    XCTAssertEqual(other.wait(timeout: .now() + 3), .success, "probes waiting for the environment stalled the pool")
    gate.open()
    let deadline = DispatchTime.now() + 10
    let finishedInTime = (0..<probes).prefix(while: { _ in finished.wait(timeout: deadline) == .success }).count
    XCTAssertEqual(finishedInTime, probes, "a probe never finished")
    XCTAssertEqual(runner.homes, Array(repeating: "/private/tmp/xp", count: probes))
  }
}

/// A base environment whose reads wait until the test opens it (at most 30 s), like a read of the
/// login environment while the login shell works.
private final class EnvironmentGate: @unchecked Sendable {
  private let condition = NSCondition()
  private let value: [String: String]
  private var isOpen = false

  init(_ value: [String: String]) {
    self.value = value
  }

  func read() -> [String: String] {
    let deadline = Date(timeIntervalSinceNow: 30)
    return condition.withLock {
      while !isOpen, condition.wait(until: deadline) {}
      return value
    }
  }

  func open() {
    condition.withLock {
      isOpen = true
      condition.broadcast()
    }
  }
}

/// Runs nothing: notes each command's `CODEX_HOME` and answers "could not start" at once.
private final class CountingRunner: ProbeRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []

  func run(_ command: ProbeCommand) async -> ProbeRunResult {
    lock.withLock { seen.append(command.environment["CODEX_HOME"] ?? "") }
    return ProbeRunResult(stdout: Data(), stderr: "", exitStatus: nil, timedOut: false, processID: 0)
  }

  var homes: [String] { lock.withLock { seen } }
}

/// A base environment that counts its reads and can change between them.
private final class CountingEnvironment: @unchecked Sendable {
  private let lock = NSLock()
  private var value: [String: String]
  private var count = 0

  init(_ value: [String: String]) {
    self.value = value
  }

  func read() -> [String: String] {
    lock.withLock {
      count += 1
      return value
    }
  }

  func set(_ newValue: [String: String]) { lock.withLock { value = newValue } }
  var reads: Int { lock.withLock { count } }
}
