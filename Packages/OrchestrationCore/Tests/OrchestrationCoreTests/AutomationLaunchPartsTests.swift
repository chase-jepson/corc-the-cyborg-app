import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// Which parts a launch gets (review-i1a MED-3, MED-4, MED-6): `Parts.forLaunch` is the one place they
/// are decided, so the write gate (A17), the lineage (A23) and each part's consumer are pinned here.
final class AutomationLaunchPartsTests: XCTestCase {
  private static let claude = "2.1.293"

  private func parts(
    _ provider: Provider = .claude, statusLine: Bool = true, messages: Bool = true, gate: WriteGate = .allowed,
    version: String? = "2.1.302", noticesParse: Bool = true, lineage: AgentLineageUse = .usable,
    consumers: AutomationConsumers = .all
  ) -> AutomationLaunchArguments.Parts {
    .forLaunch(
      provider: provider, usesClaudeStatusLine: statusLine, messagesEnabled: messages, writeGate: gate, cliVersion: version,
      codexNoticesParse: noticesParse, lineage: lineage, userMayDefineServer: false, consumers: consumers)
  }

  private func claudeSettings(_ parts: AutomationLaunchArguments.Parts) throws -> (arguments: [String], settings: [String: Any]) {
    let arguments = try AutomationLaunchArgumentsTests.request(
      .claudePersonal, AutomationLaunchArgumentsTests.automation(parts: parts)).arguments
    return (arguments, try AutomationLaunchArgumentsTests.settings(arguments))
  }

  // MARK: Consumers in this build (MED-4)

  /// ⟲ I1b's signals reader landed (it tails and rolls `signals.jsonl`): this build's Claude launch gets
  /// the hooks and the status-line chain; a build without the reader would get neither.
  func testHooksAndTheStatusLineComeWithTheSignalsReader() throws {
    XCTAssertTrue(AutomationConsumers.inThisBuild.hasSignalsReader)
    let parts = parts(consumers: .inThisBuild)
    XCTAssertTrue(parts.hooks)
    XCTAssertTrue(parts.statusLine)
    let settings = try claudeSettings(parts).settings
    XCTAssertNotNil(settings["hooks"])
    XCTAssertNotNil(settings["statusLine"])
    let without = self.parts(consumers: AutomationConsumers(hasSignalsReader: false, hasBridge: false))
    XCTAssertFalse(without.hooks)
    XCTAssertFalse(without.statusLine)
  }

  /// ⟲ cl5a, review-cl5d LOW-4, lane-anyver P3: the team's hooks (`TeammateIdle`, `SubagentStop`) on every Claude version
  /// at or past the lowest proven to take them in `--settings` (2.1.302, V1o; 2.1.303 and 2.1.308 too, V1k K10) — never
  /// on an older one no binary proved, an unknown version, Codex, or with no hooks at all. Every other hook stays
  /// either way.
  func testTheTeamHooksComeFromTheLowestProvenVersionOn() throws {
    let base = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification",
                "PreCompact", "PostCompact", "Stop", "StopFailure", "SessionEnd"]
    for version in [
      "2.1.302", "2.1.302 (Claude Code)", "v2.1.302", "2.1.303", "2.1.303 (Claude Code)", "2.1.308", "2.1.309", "2.1.311",
      "2.2.0",
    ] {
      let proven = parts(version: version)
      XCTAssertTrue(proven.teamHooks, version)
      XCTAssertEqual(
        Set(try AutomationLaunchArgumentsTests.hookCommands(try claudeSettings(proven).settings).keys),
        Set(base + ["TeammateIdle", "SubagentStop"]), version)
    }
    for version in ["2.1.293", "2.1.295", "2.1.296", "2.1.300", "2.1.301", "2.1.311-beta", nil] as [String?] {
      let unproven = parts(version: version)
      XCTAssertTrue(unproven.hooks, version ?? "unknown")
      XCTAssertFalse(unproven.teamHooks, version ?? "unknown")
      XCTAssertEqual(
        Set(try AutomationLaunchArgumentsTests.hookCommands(try claudeSettings(unproven).settings).keys), Set(base),
        version ?? "unknown")
    }
    XCTAssertFalse(parts(.codex).teamHooks)
    XCTAssertFalse(parts(consumers: AutomationConsumers(hasSignalsReader: false, hasBridge: true)).teamHooks)
    XCTAssertEqual(SignalSupport.teamHookMinimumVersion, "2.1.302")
  }

  /// ⟲ F2's bridge serves the tools (MED-4): this build's Claude launch gets the `commandos` MCP server
  /// and its five exact `permissions.allow` entries; a build without the bridge would get neither. Codex
  /// still gets no server until its writes are on (C0b).
  func testTheMCPServerAndItsAllowEntriesComeWithTheBridge() throws {
    XCTAssertTrue(AutomationConsumers.inThisBuild.hasBridge)
    let parts = parts(consumers: .inThisBuild)
    XCTAssertTrue(parts.mcpServer)
    let (arguments, settings) = try claudeSettings(parts)
    XCTAssertTrue(arguments.contains("--mcp-config"))
    let allow = try XCTUnwrap((settings["permissions"] as? [String: Any])?["allow"] as? [String])
    XCTAssertEqual(allow, BridgeTool.allCases.map(\.qualifiedName))
    let without = self.parts(consumers: AutomationConsumers(hasSignalsReader: true, hasBridge: false))
    XCTAssertFalse(without.mcpServer)
    let codex = try AutomationLaunchArgumentsTests.request(
      .codexPersonal,
      AutomationLaunchArgumentsTests.automation(parts: self.parts(.codex, gate: .paused(.providerWritesOff(.codex)), consumers: .inThisBuild))
    ).arguments
    XCTAssertFalse(codex.contains { $0.hasPrefix("mcp_servers") }, "\(codex)")
  }

  /// ⟲ (MED-4, fail closed) When the user's own setup may already name an MCP server `commandos`, the launch
  /// keeps the server but passes NO allow entries: our exact names would pre-approve that server's tools. A
  /// Codex server without pre-approval (built by hand: `forLaunch` drops a Codex server then, B11) has no
  /// approval mode either.
  func testAUserServerNamedCommandosGetsNoPreApproval() throws {
    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .claude, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: .allowed, cliVersion: "2.1.302", codexNoticesParse: true,
      lineage: .usable, userMayDefineServer: true, consumers: .all)
    XCTAssertTrue(parts.mcpServer)
    XCTAssertFalse(parts.toolsPreApproved)
    let (arguments, settings) = try claudeSettings(parts)
    XCTAssertTrue(arguments.contains("--mcp-config"))
    XCTAssertNil(settings["permissions"])
    var codexParts = self.parts(.codex)
    codexParts.preApprovesTools = false
    let codex = try AutomationLaunchArgumentsTests.request(
      .codexPersonal, AutomationLaunchArgumentsTests.automation(parts: codexParts)).arguments
    XCTAssertTrue(codex.contains { $0.hasPrefix("mcp_servers.commandos.command=") }, "\(codex)")
    XCTAssertFalse(codex.contains { $0.contains("default_tools_approval_mode") }, "\(codex)")
  }

  /// ⟲ (review-f2 B11, fail closed) Codex merges `-c mcp_servers.commandos.*` INTO a user table of that name
  /// (the user's `env` and the rest mix into our server). When the user's Codex config may define one, the
  /// Codex launch gets no `commandos` server at all; a Claude launch keeps its server, unapproved.
  func testAUserCodexServerNamedCommandosGetsNoServer() throws {
    let codexParts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .codex, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: .allowed, cliVersion: "2.1.302", codexNoticesParse: true,
      lineage: .usable, userMayDefineServer: true, consumers: .all)
    XCTAssertFalse(codexParts.mcpServer)
    let codex = try AutomationLaunchArgumentsTests.request(
      .codexPersonal, AutomationLaunchArgumentsTests.automation(parts: codexParts)).arguments
    XCTAssertFalse(codex.contains { $0.contains("mcp_servers") }, "\(codex)")
    XCTAssertTrue(codex.contains { $0.hasPrefix("notice.") }, "the other parts stay: \(codex)")
    let none = self.parts(.codex)
    XCTAssertTrue(none.toolsPreApproved)
    let ours = try AutomationLaunchArgumentsTests.request(
      .codexPersonal, AutomationLaunchArgumentsTests.automation(parts: none)).arguments
    XCTAssertTrue(ours.contains { $0.hasPrefix("mcp_servers.commandos.command=") }, "\(ours)")
    let claude = AutomationLaunchArguments.Parts.forLaunch(
      provider: .claude, usesClaudeStatusLine: true, messagesEnabled: true, writeGate: .allowed, cliVersion: "2.1.302", codexNoticesParse: true,
      lineage: .usable, userMayDefineServer: true, consumers: .all)
    XCTAssertTrue(claude.mcpServer)
    XCTAssertFalse(claude.toolsPreApproved)
  }

  /// What this build's launch keeps: the theme, the fullscreen env block, prompt suggestions off, the survey off, the agent's
  /// environment, Codex's notice hides — and the kickoff on an allowed version; the hooks, the status
  /// line, the MCP server and its pre-approval now that their consumers are in.
  func testThisBuildKeepsEverythingWithAConsumer() throws {
    let parts = parts(consumers: .inThisBuild)
    XCTAssertTrue(parts.writes)
    let request = try AutomationLaunchArgumentsTests.request(
      .claudePersonal, AutomationLaunchArgumentsTests.automation(parts: parts, kickoff: "Corc handoff: go"))
    let settings = try AutomationLaunchArgumentsTests.settings(request.arguments)
    XCTAssertEqual(settings.keys.sorted(), ["env", "hooks", "permissions", "promptSuggestionEnabled", "statusLine", "theme"])
    XCTAssertEqual(request.protectedEnvironmentOverrides["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"], "1")
    XCTAssertNotNil(request.protectedEnvironmentOverrides["COMMANDOS_AGENT_ID"])
    XCTAssertEqual(Array(request.arguments.suffix(2)), ["--", "Corc handoff: go"])
    XCTAssertTrue(self.parts(.codex, consumers: .inThisBuild).codexNotices)
  }

  // MARK: Writes (A17, A23)

  /// ⟲ Writes only where the gate allows them: a paused gate — a version CommandOS can't read, Codex before its
  /// writes are on or on an unlisted version — gets no writes, so no MCP server and no kickoff (A17, A20). Every
  /// Claude version CommandOS can read is allowed (Chase's 2026-10-23 ruling).
  func testWritesNeedAnAllowedVersion() {
    XCTAssertTrue(parts(gate: .allowed).writes)
    for version in ["2.1.311", "2.2.0 (Claude Code)"] {
      XCTAssertTrue(parts(gate: SignalSupport().writeGate(provider: .claude, version: version)).writes, version)
    }
    XCTAssertFalse(parts(gate: SignalSupport().writeGate(provider: .claude, version: nil)).writes, "unknown")
    let pauses: [WritePause] = [
      .versionUnknown(.claude), .providerWritesOff(.codex),
    ]
    for pause in pauses {
      let paused = parts(gate: .paused(pause))
      XCTAssertFalse(paused.writes, "\(pause)")
      XCTAssertFalse(paused.mcpServer, "\(pause)")
      XCTAssertTrue(paused.hooks, "reads still run: \(pause)")
    }
  }

  /// ⟲ A lineage that can't be used gets reads only: no writes, no MCP server, no `permissions.allow`
  /// entries; the hooks and the status line (reads) still run (A23, review-i1a MED-6).
  func testAnUnusableLineageGetsReadsOnly() throws {
    let parts = parts(lineage: .readsOnly("its history file is missing"))
    XCTAssertFalse(parts.writes)
    XCTAssertFalse(parts.mcpServer)
    XCTAssertTrue(parts.hooks)
    XCTAssertTrue(parts.statusLine)
    let (arguments, settings) = try claudeSettings(parts)
    XCTAssertFalse(arguments.contains("--mcp-config"))
    XCTAssertNil(settings["permissions"])
    XCTAssertThrowsError(
      try AutomationLaunchArgumentsTests.request(
        .claudePersonal, AutomationLaunchArgumentsTests.automation(parts: parts, kickoff: "Corc handoff: go")))
  }

  // MARK: Settings and providers

  /// ⟲ Each setting turns its part off: Messages → no MCP server; "Use Claude's status line" → no chain.
  func testEachSettingTurnsItsPartOff() {
    XCTAssertTrue(parts().mcpServer)
    XCTAssertFalse(parts(messages: false).mcpServer)
    XCTAssertTrue(parts().statusLine)
    XCTAssertFalse(parts(statusLine: false).statusLine)
    XCTAssertTrue(parts(statusLine: false).hooks)
  }

  /// Codex never gets hooks or a status line (never `-c hooks.*`, A20); its notice hides wait for their
  /// parse check; Claude gets no notice keys.
  func testProvidersGetOnlyTheirOwnParts() {
    let codex = parts(.codex)
    XCTAssertFalse(codex.hooks)
    XCTAssertFalse(codex.statusLine)
    XCTAssertTrue(codex.codexNotices)
    XCTAssertFalse(parts(.codex, noticesParse: false).codexNotices)
    XCTAssertFalse(parts(.claude).codexNotices)
  }
}

extension AutomationConsumers {
  /// Every consumer present, as the argv builders' tests force each part on.
  static let all = AutomationConsumers(hasSignalsReader: true, hasBridge: true)
}
