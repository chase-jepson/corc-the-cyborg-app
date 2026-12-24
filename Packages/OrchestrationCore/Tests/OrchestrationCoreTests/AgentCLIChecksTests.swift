import Foundation
@testable import OrchestrationCore
import XCTest

/// The no-spend CLI checks an automation launch reads (core-three §3.6, §3.11): the exact version, and
/// whether Codex parses the `notice.*` keys. Cached per binary; unknown is "no" (fail closed); a launch
/// never waits for one.
final class AgentCLIChecksTests: XCTestCase {
  private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var arguments: [[String]] = []
    func add(_ value: [String]) { lock.withLock { arguments.append(value) } }
    var all: [[String]] { lock.withLock { arguments } }
  }

  private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
  }

  private let binary = "/private/tmp/fixtures/no-such-claude"

  func testTheVersionIsReadOnceAndCached() {
    let calls = Calls()
    let checks = AgentCLIChecks(run: { _, arguments, _ in
      calls.add(arguments)
      return (0, "2.1.293 (Claude Code)\n")
    })
    XCTAssertEqual(checks.version(executablePath: binary, environment: [:]), "2.1.293 (Claude Code)")
    XCTAssertEqual(checks.version(executablePath: binary, environment: [:]), "2.1.293 (Claude Code)")
    XCTAssertEqual(calls.all, [["--version"]])
  }

  /// ⟲ A failed check is not retried at once, but after `failedCheckRetryInterval` it is.
  func testAFailedCheckIsRetriedOnlyAfterTheInterval() {
    let calls = Calls()
    let clock = Clock()
    let checks = AgentCLIChecks(
      run: { _, arguments, _ in
        calls.add(arguments)
        return (1, "")
      }, now: { clock.now })
    XCTAssertNil(checks.version(executablePath: binary, environment: [:]))
    XCTAssertNil(checks.version(executablePath: binary, environment: [:]))
    XCTAssertEqual(calls.all.count, 1)
    clock.advance(AgentCLIChecks.failedCheckRetryInterval)
    XCTAssertNil(checks.version(executablePath: binary, environment: [:]))
    XCTAssertEqual(calls.all.count, 2)
  }

  /// ⟲ The cache is read without waiting: a miss answers nil (writes off) and checks in the background.
  func testACachedReadNeverWaitsAndFillsInTheBackground() throws {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let checks = AgentCLIChecks(run: { _, _, _ in
      started.signal()
      _ = release.wait(timeout: .now() + 5)
      return (0, "2.1.294 (Claude Code)")
    })
    XCTAssertNil(checks.cachedVersion(executablePath: binary, environment: { [:] }))
    XCTAssertEqual(started.wait(timeout: .now() + 5), .success, "a background check started")
    XCTAssertNil(checks.cachedVersion(executablePath: binary, environment: { [:] }), "still running: still no")
    release.signal()
    let deadline = Date().addingTimeInterval(5)
    while checks.cachedVersion(executablePath: binary, environment: { [:] }) == nil, Date() < deadline {
      usleep(10_000)
    }
    XCTAssertEqual(checks.cachedVersion(executablePath: binary, environment: { [:] }), "2.1.294 (Claude Code)")
  }

  // MARK: Codex notices

  func testTheNoticeCheckListsServersWithTheKeysAndNoModel() {
    XCTAssertEqual(
      CodexConfigCheck.arguments(keys: AutomationLaunchArguments.codexNoticeKeys),
      [
        "-c", "notice.hide_rate_limit_model_nudge=true", "-c", "notice.hide_full_access_warning=true",
        "-c", "notice.hide_world_writable_warning=true", "mcp", "list",
      ])
  }

  /// ⟲ Codex printed a config-load error with exit status 0 in C0: the output decides too.
  func testAConfigLoadErrorFailsTheCheckWhateverTheExitStatus() {
    XCTAssertTrue(CodexConfigCheck.passed(exitStatus: 0, output: "Name  Command\nchrome  npx\n"))
    XCTAssertFalse(CodexConfigCheck.passed(exitStatus: 0, output: "Error: failed to load bootstrap configuration\n"))
    XCTAssertFalse(CodexConfigCheck.passed(exitStatus: 1, output: ""))
    XCTAssertFalse(CodexConfigCheck.passed(exitStatus: nil, output: ""))
  }

  func testTheNoticeAnswerIsKeptPerCodexHome() {
    let calls = Calls()
    let checks = AgentCLIChecks(run: { _, arguments, environment in
      calls.add(arguments)
      return environment["CODEX_HOME"] == "/private/tmp/good" ? (0, "") : (0, "Error: failed to load")
    })
    let good = "/private/tmp/good"
    let bad = "/private/tmp/bad"
    XCTAssertTrue(checks.codexNoticesParse(executablePath: binary, codexHome: good, environment: ["CODEX_HOME": good]))
    XCTAssertFalse(checks.codexNoticesParse(executablePath: binary, codexHome: bad, environment: ["CODEX_HOME": bad]))
    XCTAssertTrue(checks.codexNoticesParse(executablePath: binary, codexHome: good, environment: ["CODEX_HOME": good]))
    XCTAssertEqual(calls.all.count, 2)
  }

  // MARK: The real runner

  /// The bounded runner runs a real program with exactly the environment it is given.
  func testTheBoundedRunnerUsesTheGivenEnvironment() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("i1a-cli-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let script = folder.appendingPathComponent("fake-cli")
    try Data("#!/bin/sh\necho \"$1 $MARK\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let result = AgentCLIChecks.boundedRun(script.path, ["--version"], ["MARK": "ok", "PATH": "/usr/bin:/bin"])
    XCTAssertEqual(result.exitStatus, 0)
    XCTAssertEqual(result.output, "--version ok\n")
  }
}
