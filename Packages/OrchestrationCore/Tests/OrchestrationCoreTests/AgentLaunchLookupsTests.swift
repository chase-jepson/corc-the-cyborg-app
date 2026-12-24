import AgentBridgeCore
import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// review-f2 N1: a lookup answer more than `LaunchLookupFreshness.maximumAge` old is unknown, and a launch
/// fails closed on both paths — no pre-approval (MED-4), no chained user command (the status line).
final class AgentLaunchLookupsTests: XCTestCase {
  private let account = "/private/tmp/fixtures/claude-personal"
  private let folder = "/private/tmp/project"

  private let codexHome = "/private/tmp/fixtures/codex-home-personal"

  private func lookups(
    server: UserConfig<UserServerCheck> = UserConfig(.none),
    statusLine: UserConfig<ClaudeStatusLineResolver.Lookup> = UserConfig(.none),
    codexServer: UserConfig<UserServerCheck> = UserConfig(.none),
    clock: LookupClock, reads: DeferredReads
  ) -> AgentLaunchLookups {
    AgentLaunchLookups(
      claudeServer: { _ in server.value }, claudeStatusLine: { _ in statusLine.value },
      codexServer: { _ in codexServer.value }, clock: { clock.now }, startThread: reads.start)
  }

  private func claudeSettings(userMayDefineServer: Bool, statusLine: ClaudeStatusLine?) throws -> [String: Any] {
    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .claude, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: .allowed, cliVersion: "2.1.302",
      codexNoticesParse: false, lineage: .usable, userMayDefineServer: userMayDefineServer, consumers: .all)
    let automation = AutomationLaunchArgumentsTests.automation(parts: parts, statusLine: statusLine)
    return try AutomationLaunchArgumentsTests.settings(
      try AutomationLaunchArgumentsTests.request(.claudePersonal, automation).arguments)
  }

  /// ⟲ review-kickoff LOW-3: a New Session (`LaunchLookupWait.never`, corc4's B9 rule — what it had on the main thread
  /// before K1c) waits for no lookup: a status line not read yet installs CommandOS's with nothing chained. A relaunch
  /// (`.briefly`) waits its bound for the read, and one still missing then gets none of ours.
  func testANewSessionWaitsForNoLookupAndARelaunchWaitsItsBound() throws {
    let reads = DeferredReads()
    let slowDisk = DispatchSemaphore(value: 0)
    let lookups = AgentLaunchLookups(
      claudeServer: { _ in .none },
      claudeStatusLine: { _ in
        _ = slowDisk.wait(timeout: .now() + 5)
        return .found(ClaudeStatusLine(command: "slow-status-line"))
      },
      codexServer: { _ in .none }, clock: { LookupClock().now }, startThread: reads.start)
    defer { slowDisk.signal() }

    let asked = Date()
    let newSession = lookups.claudeStatusLine(account: account, launchDirectory: folder, waitingUpTo: LaunchLookupWait.never.seconds)
    XCTAssertLessThan(Date().timeIntervalSince(asked), 0.2, "a New Session waited for its status line")
    XCTAssertEqual(newSession, .none, "CommandOS's status line, nothing chained")
    let settings = try claudeSettings(userMayDefineServer: false, statusLine: newSession.statusLine)
    XCTAssertNotNil(settings["statusLine"], "a New Session lost CommandOS's status line")

    let relaunch = lookups.claudeStatusLine(account: account, launchDirectory: folder, waitingUpTo: LaunchLookupWait.briefly.seconds)
    XCTAssertEqual(relaunch, .unknown, "a relaunch's status line still unread at its bound gets none of ours")
    XCTAssertEqual(LaunchLookupWait.briefly.seconds, ClaudeStatusLineResolver.lookupTimeout)
  }

  /// ⟲ MED-4: the user added a `commandos` MCP server after the last read. A main-thread launch more than
  /// 30 s after that read pre-approves nothing, and says it couldn't check (B5); read again, the answer
  /// says defined.
  func testAStaleServerAnswerPreApprovesNothing() throws {
    let clock = LookupClock()
    let reads = DeferredReads()
    let server = UserConfig(UserServerCheck.none)
    let lookups = lookups(server: server, clock: clock, reads: reads)
    lookups.warm(claudeAccounts: [account], launchDirectories: [folder])
    reads.runAll()
    XCTAssertEqual(lookups.claudeServer(account: account, launchDirectory: folder, waitingUpTo: nil), .none)
    XCTAssertNotNil(try claudeSettings(userMayDefineServer: false, statusLine: nil)["permissions"])
    server.value = .defined

    clock.advance(LaunchLookupFreshness.maximumAge + 1)
    let stale = lookups.claudeServer(account: account, launchDirectory: folder, waitingUpTo: nil)

    XCTAssertEqual(stale, .unchecked, "a stale \"none\" counted")
    XCTAssertNil(try claudeSettings(userMayDefineServer: stale.mayDefineServer, statusLine: nil)["permissions"])
    reads.runAll()
    XCTAssertEqual(lookups.claudeServer(account: account, launchDirectory: folder, waitingUpTo: nil), .defined)
  }

  /// ⟲ The status line: the user changed it after the last read. A main-thread launch more than 30 s after
  /// that read installs CommandOS's status line with nothing chained — never the old command; a launch off
  /// the main thread reads it again and chains the new one.
  func testAStaleStatusLineChainsNothingOnTheMainThread() throws {
    let clock = LookupClock()
    let reads = DeferredReads()
    let statusLine = UserConfig(ClaudeStatusLineResolver.Lookup.found(ClaudeStatusLine(command: "old-status-line")))
    let lookups = lookups(statusLine: statusLine, clock: clock, reads: reads)
    lookups.warm(claudeAccounts: [account], launchDirectories: [folder])
    reads.runAll()
    statusLine.value = .found(ClaudeStatusLine(command: "new-status-line"))

    clock.advance(LaunchLookupFreshness.maximumAge + 1)
    let onMain = lookups.claudeStatusLine(account: account, launchDirectory: folder, waitingUpTo: nil)

    XCTAssertEqual(onMain, .none)
    let settings = try claudeSettings(userMayDefineServer: false, statusLine: onMain.statusLine)
    let command = try XCTUnwrap((settings["statusLine"] as? [String: Any])?["command"] as? String)
    let words = try ShellCommandRunner.arguments(of: command)
    XCTAssertTrue(words.contains("statusline"), command)
    XCTAssertFalse(words.contains("--"), "a user command was chained: \(command)")
    let offMain = lookups.claudeStatusLine(account: account, launchDirectory: folder, waitingUpTo: 1)
    XCTAssertEqual(offMain, .found(ClaudeStatusLine(command: "new-status-line")))
  }

  /// ⟲ The real lookups read the user's own files, read-only: a `commandos` server in the account's
  /// `.claude.json` and the status line in its `settings.json`.
  func testTheRealLookupsReadTheUsersFiles() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-lookups-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let account = root.appendingPathComponent("claude-account", isDirectory: true)
    let project = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)
    let wait: TimeInterval = 2
    XCTAssertEqual(lookups.claudeServer(account: account.path, launchDirectory: project.path, waitingUpTo: wait), .none)
    XCTAssertEqual(lookups.claudeStatusLine(account: account.path, launchDirectory: project.path, waitingUpTo: wait), .none)

    try Data(#"{"mcpServers":{"commandos":{"command":"mine"}}}"#.utf8).write(to: account.appendingPathComponent(".claude.json"))
    try Data(#"{"statusLine":{"type":"command","command":"my-line"}}"#.utf8).write(to: account.appendingPathComponent("settings.json"))
    let other = account.appendingPathComponent("other", isDirectory: true).path

    XCTAssertEqual(lookups.claudeServer(account: account.path, launchDirectory: other, waitingUpTo: wait), .defined)
    // review-f6 B5: a file it can't read is "couldn't check", never "found one".
    try Data("not json".utf8).write(to: account.appendingPathComponent(".claude.json"))
    let third = account.appendingPathComponent("third", isDirectory: true).path
    XCTAssertEqual(lookups.claudeServer(account: account.path, launchDirectory: third, waitingUpTo: wait), .unchecked)
    XCTAssertEqual(
      lookups.claudeStatusLine(account: account.path, launchDirectory: other, waitingUpTo: wait),
      .found(ClaudeStatusLine(command: "my-line")))
  }

  /// ⟲ (review-f2 B11) Codex: the user's Codex config gained a `commandos` server after the last read. A
  /// main-thread launch more than 30 s after it gets no server at all; with none defined and a fresh
  /// answer, it gets ours.
  func testAStaleCodexAnswerDropsTheServer() throws {
    let clock = LookupClock()
    let reads = DeferredReads()
    let codexServer = UserConfig(UserServerCheck.none)
    let lookups = lookups(codexServer: codexServer, clock: clock, reads: reads)
    lookups.warm(claudeAccounts: [], codexHomes: [codexHome], launchDirectories: [folder])
    reads.runAll()
    XCTAssertEqual(lookups.codexServer(codexHome: codexHome, launchDirectory: folder, waitingUpTo: nil), .none)
    codexServer.value = .defined

    clock.advance(LaunchLookupFreshness.maximumAge + 1)
    let stale = lookups.codexServer(codexHome: codexHome, launchDirectory: folder, waitingUpTo: nil)

    XCTAssertEqual(stale, .unchecked, "a stale \"none\" counted")
    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .codex, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: .allowed, cliVersion: "2.1.302",
      codexNoticesParse: false, lineage: .usable, userMayDefineServer: stale.mayDefineServer, consumers: .all)
    let arguments = try AutomationLaunchArgumentsTests.request(
      .codexPersonal, AutomationLaunchArgumentsTests.automation(parts: parts)).arguments
    XCTAssertFalse(arguments.contains { $0.contains("mcp_servers") }, "\(arguments)")
  }

  /// ⟲ The real Codex lookup reads the account's own `config.toml` in its CODEX_HOME, read-only.
  func testTheRealCodexLookupReadsTheAccountsConfig() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-codex-lookups-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("codex-home", isDirectory: true)
    let project = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)
    let wait: TimeInterval = 2
    try Data("[mcp_servers.github]\ncommand = \"npx\"\n".utf8).write(to: home.appendingPathComponent("config.toml"))
    XCTAssertEqual(lookups.codexServer(codexHome: home.path, launchDirectory: project.path, waitingUpTo: wait), .none)

    try Data("[mcp_servers.commandos]\nenv = { A = \"1\" }\n".utf8).write(to: home.appendingPathComponent("config.toml"))
    let other = project.appendingPathComponent("other", isDirectory: true).path

    XCTAssertEqual(lookups.codexServer(codexHome: home.path, launchDirectory: other, waitingUpTo: wait), .defined)
  }

  /// ⟲ (review-cx) A 1000-level `.codex/config.toml` in a folder above the launch — read by the real
  /// lookup on its own thread — is "couldn't check", never a crash.
  func testADeepCodexProjectConfigIsUncheckedNeverACrash() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-deep-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("codex-home", isDirectory: true)
    let repo = root.appendingPathComponent("repo", isDirectory: true)
    let launch = repo.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    let deep = "a = " + String(repeating: "[", count: 1000) + String(repeating: "]", count: 1000) + "\n"
    try Data(deep.utf8).write(to: repo.appendingPathComponent(".codex/config.toml"))
    let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)

    XCTAssertEqual(lookups.codexServer(codexHome: home.path, launchDirectory: launch.path, waitingUpTo: 2), .unchecked)
  }

  /// (review-cx scan) A deeply nested `.mcp.json` above the launch folder — read by the real Claude lookup
  /// on its own thread — is "couldn't check", never a crash.
  func testADeepClaudeProjectFileIsUncheckedNeverACrash() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-deepjson-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let account = root.appendingPathComponent("claude-account", isDirectory: true)
    let launch = root.appendingPathComponent("repo/sub", isDirectory: true)
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    for depth in [600, 100_000] {
      let deep = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
      try Data(deep.utf8).write(to: root.appendingPathComponent("repo/.mcp.json"))
      let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)
      XCTAssertEqual(lookups.claudeServer(account: account.path, launchDirectory: launch.path, waitingUpTo: 2), .unchecked)
    }
  }

  /// A fresh answer is used as it is, on the main thread too: within 30 s of its read, a launch takes it.
  func testAFreshAnswerIsUsedOnTheMainThread() {
    let clock = LookupClock()
    let reads = DeferredReads()
    let lookups = lookups(
      statusLine: UserConfig(.found(ClaudeStatusLine(command: "mine"))), clock: clock, reads: reads)
    lookups.warm(claudeAccounts: [account], launchDirectories: [folder])
    reads.runAll()

    clock.advance(LaunchLookupFreshness.maximumAge)

    XCTAssertEqual(lookups.claudeServer(account: account, launchDirectory: folder, waitingUpTo: nil), .none)
    XCTAssertEqual(
      lookups.claudeStatusLine(account: account, launchDirectory: folder, waitingUpTo: nil),
      .found(ClaudeStatusLine(command: "mine")))
  }
}
