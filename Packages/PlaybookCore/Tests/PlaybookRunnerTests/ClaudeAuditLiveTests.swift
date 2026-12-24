import CommandOSShell
import Foundation
import OrchestrationCore
import PlaybookCore
import PlaybookRunner
import SessionAllocation
import XCTest

/// Live: the pinned command, the environment and the attestation against the REAL Claude CLI. Skipped
/// unless both variables are set, so the gate never spends. Each run is haiku with a one-line prompt:
///
///   COMMANDOS_LIVE_CLAUDE=<absolute path to claude> \
///   COMMANDOS_LIVE_COPY=<a scratch git worktree under /private/tmp holding README.md> \
///   swift test --filter ClaudeAuditLiveTests
///
/// Uses the account in Claude's default home (`~/.claude`, no `CLAUDE_CONFIG_DIR`) and the real HOME.
/// Never point it at a real repository.
final class ClaudeAuditLiveTests: XCTestCase {
  private struct Live {
    let claude: URL
    let copy: URL
    let home: String
    let base: [String: String]
  }

  private func live() throws -> Live {
    let environment = ProcessInfo.processInfo.environment
    guard let claude = environment["COMMANDOS_LIVE_CLAUDE"], let copy = environment["COMMANDOS_LIVE_COPY"] else {
      throw XCTSkip("live Claude run: set COMMANDOS_LIVE_CLAUDE and COMMANDOS_LIVE_COPY")
    }
    guard copy.hasPrefix("/private/tmp/") else { throw XCTSkip("COMMANDOS_LIVE_COPY must be under /private/tmp") }
    let home = try XCTUnwrap(environment["HOME"])
    return Live(
      claude: URL(fileURLWithPath: claude), copy: URL(fileURLWithPath: copy, isDirectory: true), home: home,
      base: environment)
  }

  private func command(_ live: Live, prompt: String, model: String = "haiku") async throws -> AuditCommand {
    let defaultHome = live.home + "/.claude"
    let version = await AuditCLIVersionReader.read(
      executableURL: live.claude, environment: AuditEnvironment.stripped(live.base),
      workingDirectory: URL(fileURLWithPath: "/private/tmp"))
    let reported = try version.get()
    print("LIVE version: \(reported)")
    return try AuditCommandBuilder.make(
      AuditCommandRequest(
        account: AgentAccount(subscription: .claudePersonal, executablePath: live.claude.path, configHome: defaultHome),
        defaultClaudeConfigHome: defaultHome, reportedVersion: reported, model: model, launchDirectory: live.copy,
        prompt: Data(prompt.utf8), timeLimit: 120, baseEnvironment: live.base,
        environmentTag: UUID().uuidString))
  }

  private func run(
    _ command: AuditCommand, expecting expectation: ClaudeInitExpectation? = nil
  ) async -> (ClaudeStreamWatcher, BoundedProcessResult, [String]) {
    guard case .claudeInit(let pinned) = command.attestation else { fatalError("claude only") }
    let watcher = ClaudeStreamWatcher(expectation: expectation ?? pinned)
    let kinds = KindLog()
    let result = await BoundedProcess().run(command.processSpec, hooks: watcher.hooks(log: { kinds.record($0) }))
    print("LIVE pid=\(result.processID) stop=\(String(describing: result.stop)) end=\(String(describing: result.termination)) events=\(kinds.all)")
    return (watcher, result, kinds.all)
  }

  /// The pinned argv on the installed CLI: the init attests, the turn runs, the result is kept.
  func testLiveNoToolRunAttestsAndAnswers() async throws {
    let live = try live()
    let (watcher, result, kinds) = await run(try await command(live, prompt: "Reply OK. Use no tool."))
    XCTAssertNil(watcher.violation, "\(String(describing: watcher.violation?.message))")
    XCTAssertNil(result.stop)
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertEqual(kinds.first { !ClaudeStreamWatcher.allowedBeforeInit.contains($0) }, "system/init")
    XCTAssertEqual(watcher.result?.subtype, "success")
    XCTAssertTrue(watcher.result?.report?.contains("OK") == true, "\(String(describing: watcher.result?.report))")
  }

  /// A real Read call is attested (no kill), and its answer comes back.
  func testLiveReadToolCallIsAttested() async throws {
    let live = try live()
    let prompt = "Read README.md in the current folder and reply with its first line only."
    let (watcher, result, kinds) = await run(try await command(live, prompt: prompt))
    XCTAssertNil(watcher.violation, "\(String(describing: watcher.violation?.message))")
    XCTAssertEqual(result.termination, .exited(0))
    XCTAssertTrue(kinds.contains("assistant"))
    let readme = try String(contentsOf: live.copy.appendingPathComponent("README.md"), encoding: .utf8)
    let firstLine = readme.split(separator: "\n").first.map(String.init) ?? ""
    XCTAssertTrue(watcher.result?.report?.contains(firstLine) == true, "\(String(describing: watcher.result?.report))")
  }

  /// A mismatch on the real CLI (the watcher expects sonnet; the command asks for haiku) is killed on
  /// the init line: no assistant event, no result.
  func testLiveInitMismatchIsKilledBeforeAnyTurn() async throws {
    let live = try live()
    let command = try await command(live, prompt: "Reply OK. Use no tool.")
    guard case .claudeInit(let pinned) = command.attestation else { return XCTFail("no init check") }
    let sonnet = ClaudeInitExpectation(
      model: "sonnet", tools: pinned.tools, pinnedMinorVersions: pinned.pinnedMinorVersions,
      workingDirectory: pinned.workingDirectory)
    let (watcher, result, kinds) = await run(command, expecting: sonnet)
    guard case .initMismatch(let mismatches) = watcher.violation else {
      return XCTFail("no init mismatch: \(String(describing: watcher.violation))")
    }
    XCTAssertEqual(mismatches.count, 1)
    XCTAssertEqual(result.stop, .hookKilled)
    XCTAssertEqual(result.termination, .signaled(SIGKILL))
    XCTAssertEqual(kinds.last, "system/init", "an event arrived after the init line")
    XCTAssertTrue(kinds.allSatisfy { $0 == "system/init" || ClaudeStreamWatcher.allowedBeforeInit.contains($0) })
    XCTAssertNil(watcher.result)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: "\(ClaudeSocketCleanup.socketDirectory)/\(result.processID).sock"),
      "the killed run's messaging socket was left behind")
  }

  /// Family aliases and `[…]` suffixes attest on the real CLI, and the init's working folder is the
  /// copy — with no turn: the watcher allows one tool fewer than the CLI loads, so the init's only
  /// mismatch is that tool, and the run dies on its init line. The audit default (`opus`, Chase
  /// 2026-10-01) is first: no plain-`opus` init was recorded before it became the default.
  func testLiveAliasesAndTheWorkingFolderAttestWithoutATurn() async throws {
    let live = try live()
    for model in [PlaybookModel.auditDefault.resolved(for: .claude), "fable", "opus[1m]", "sonnet[1m]"] {
      let command = try await command(live, prompt: "Reply OK. Use no tool.", model: model)
      guard case .claudeInit(let pinned) = command.attestation else { return XCTFail("no init check") }
      let narrowed = ClaudeInitExpectation(
        model: pinned.model, tools: ["Read", "Grep"], pinnedMinorVersions: pinned.pinnedMinorVersions,
        workingDirectory: pinned.workingDirectory)
      let (watcher, result, kinds) = await run(command, expecting: narrowed)
      XCTAssertEqual(watcher.violation, .initMismatch([.tools(["Glob"])]), model)
      XCTAssertEqual(result.stop, .hookKilled, model)
      XCTAssertEqual(kinds.last, "system/init", model)
    }
  }
}

/// The `type/subtype` of every line, from the run's thread.
private final class KindLog: @unchecked Sendable {
  private let lock = NSLock()
  private var kinds: [String] = []

  func record(_ line: Data) {
    let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    let type = event?["type"] as? String ?? "unreadable"
    let kind = (event?["subtype"] as? String).map { "\(type)/\($0)" } ?? type
    lock.withLock { kinds.append(kind) }
  }

  var all: [String] { lock.withLock { kinds } }
}
