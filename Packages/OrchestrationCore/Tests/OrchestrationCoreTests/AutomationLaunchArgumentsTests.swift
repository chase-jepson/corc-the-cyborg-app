import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// Launch-arg injection (core-three plan §3.6, I1a #3): argv pinned per provider; one `--settings` that
/// keeps `theme`; the five exact tool names; every helper line from `HelperInvocation` with the data
/// root and socket (I27); the kickoff last; the agent's environment beside `COMMANDOS_AGENT_SESSION`;
/// never `autoContinueAtUsageLimit`, Codex `notify` or Codex hooks; each part off with its setting (I15).
final class AutomationLaunchArgumentsTests: XCTestCase {
  static let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])

  static let agent = AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 3)!)
  static let helperPath = "/private/tmp/fixtures/CommandOS Dev.app/Contents/Helpers/commandos-agent"
  static let dataRoot = "/private/tmp/fixtures/Application Support/CommandOS"
  static let socketPath = "/private/tmp/fixtures/Application Support/CommandOS/run/agent.sock"
  /// Every part forced on, as `Parts.forLaunch` gives once each part's consumer is in the build
  /// (`AutomationLaunchPartsTests` pins what this build gives).
  static let everything = AutomationLaunchArguments.Parts(
    hooks: true, teamHooks: true, statusLine: true, messages: true, writes: true, codexNotices: true)

  static func automation(
    parts: AutomationLaunchArguments.Parts = everything, statusLine: ClaudeStatusLine? = nil, kickoff: String? = nil,
    helperPath: String = helperPath, dataRoot: String = dataRoot, socketPath: String = socketPath
  ) -> AutomationLaunchArguments {
    AutomationLaunchArguments(
      agent: agent, helperPath: helperPath, dataRoot: dataRoot, socketPath: socketPath, parts: parts,
      userStatusLine: statusLine, kickoff: kickoff)
  }

  static func request(
    _ subscription: Subscription, _ automation: AutomationLaunchArguments?,
    banners: AgentBannerEnvironment = .untouched, conversation: AgentConversationLaunch? = nil
  ) throws -> SessionLaunchRequest {
    try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: subscription, model: "opus", projectDirectory: "/private/tmp/project", conversation: conversation,
      banners: banners, automation: automation)
  }

  /// The one `--settings` object of a Claude launch.
  static func settings(_ arguments: [String]) throws -> [String: Any] {
    XCTAssertEqual(arguments.filter { $0 == "--settings" }.count, 1, "one --settings: \(arguments)")
    let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
  }

  static func hookCommands(_ settings: [String: Any]) throws -> [String: String] {
    let hooks = try XCTUnwrap(settings["hooks"] as? [String: [[String: Any]]])
    return try hooks.mapValues { groups in
      XCTAssertEqual(groups.count, 1)
      let entries = try XCTUnwrap(groups.first?["hooks"] as? [[String: String]])
      XCTAssertEqual(entries.count, 1)
      XCTAssertEqual(entries.first?["type"], "command")
      return try XCTUnwrap(entries.first?["command"])
    }
  }

  // MARK: Claude

  /// ⟲ Claude's argv: conversation, model, ONE `--settings`, then `--mcp-config`; never `--allowedTools`,
  /// `--strict-mcp-config` or a second `--settings`.
  func testTheClaudeArgvIsPinned() throws {
    let sessionID = UUID()
    let arguments = try Self.request(.claudePersonal, Self.automation(), conversation: .new(sessionID: sessionID)).arguments
    XCTAssertEqual(arguments.count, 8, "\(arguments)")
    XCTAssertEqual(Array(arguments[0..<4]), ["--session-id", sessionID.uuidString.lowercased(), "--model", "opus"])
    XCTAssertEqual(arguments[4], "--settings")
    XCTAssertEqual(arguments[6], "--mcp-config")
    for refused in ["--allowedTools", "--allowed-tools", "--strict-mcp-config", "--dangerously-skip-permissions"] {
      XCTAssertFalse(arguments.contains(refused), refused)
    }
  }

  /// ⟲ The one `--settings` keeps `theme` and carries the hooks, the status line,
  /// `promptSuggestionEnabled:false` and the five exact tool names — no wildcard (A21).
  func testTheOneSettingsKeepsTheThemeAndCarriesEveryPart() throws {
    let settings = try Self.settings(try Self.request(.claudePersonal, Self.automation()).arguments)
    XCTAssertEqual(settings["theme"] as? String, "auto")
    XCTAssertEqual(settings["promptSuggestionEnabled"] as? Bool, false)
    XCTAssertEqual(
      Set(try Self.hookCommands(settings).keys),
      ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification",
       "PreCompact", "PostCompact", "Stop", "StopFailure", "SessionEnd", "TeammateIdle", "SubagentStop"])
    let allow = try XCTUnwrap((settings["permissions"] as? [String: Any])?["allow"] as? [String])
    XCTAssertEqual(
      allow,
      ["mcp__commandos__list_sessions", "mcp__commandos__send_message", "mcp__commandos__read_messages",
       "mcp__commandos__ack_message", "mcp__commandos__message_status"])
    XCTAssertEqual(allow, BridgeTool.allCases.map(\.qualifiedName))
    XCTAssertFalse(allow.contains { $0.contains("*") })
    XCTAssertEqual((settings["statusLine"] as? [String: Any])?["type"] as? String, "command")
  }

  /// ⟲ Claude's own auto-continue is never passed (fold A): it would pin the value and hide its row.
  func testAutoContinueIsNeverPassed() throws {
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      let request = try Self.request(subscription, Self.automation(statusLine: ClaudeStatusLine(command: "x")))
      let text = (request.arguments + request.environmentOverrides.keys + request.protectedEnvironmentOverrides.keys)
        .joined(separator: " ")
      XCTAssertFalse(text.contains("autoContinueAtUsageLimit"), text)
      XCTAssertFalse(text.lowercased().contains("autocontinue"), text)
    }
  }

  /// The MCP server: the helper and its `mcp` arguments as an argv array (no shell), data root and
  /// socket included (I27).
  func testTheMCPConfigIsAnArgvArrayWithTheDataRootAndSocket() throws {
    let arguments = try Self.request(.claudePersonal, Self.automation()).arguments
    let index = try XCTUnwrap(arguments.firstIndex(of: "--mcp-config"))
    let config = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any])
    let server = try XCTUnwrap((config["mcpServers"] as? [String: Any])?["commandos"] as? [String: Any])
    XCTAssertEqual(server["command"] as? String, Self.helperPath)
    let invocation = try HelperInvocation.parse(try XCTUnwrap(server["args"] as? [String]))
    XCTAssertEqual(
      invocation,
      HelperInvocation(subcommand: .mcp, dataRoot: Self.dataRoot, socketPath: Self.socketPath, agent: Self.agent))
  }

  /// ⟲ Every hook and status-line command names the agent's generation, the data root and the socket
  /// (I27) and the right event.
  func testEveryHelperCommandCarriesTheDataRootSocketAndEvent() throws {
    let settings = try Self.settings(try Self.request(.claudePersonal, Self.automation()).arguments)
    for (event, command) in try Self.hookCommands(settings) {
      let invocation = try HelperInvocation.parse(try ShellCommandRunner.arguments(of: command))
      XCTAssertEqual(
        invocation,
        HelperInvocation(
          subcommand: .hook, dataRoot: Self.dataRoot, socketPath: Self.socketPath, agent: Self.agent, event: event))
    }
    let statusLine = try XCTUnwrap((settings["statusLine"] as? [String: Any])?["command"] as? String)
    XCTAssertEqual(
      try HelperInvocation.parse(try ShellCommandRunner.arguments(of: statusLine)),
      HelperInvocation(subcommand: .statusline, dataRoot: Self.dataRoot, socketPath: Self.socketPath, agent: Self.agent))
  }

  /// ⟲ (I29) Run through `/bin/sh -c` exactly as Claude runs it, a hook or status-line command whose helper
  /// path, data root, socket and the user's own command hold spaces, both quote kinds, `$` and `;`
  /// reaches the helper with every argument intact — his command as ONE argument after `--`.
  func testShellCommandsSurviveSpacesQuotesDollarsAndSemicolons() throws {
    let folder = try ShellCommandRunner.makeFolder(named: #"Command'OS "Dev" $HOME; app"#)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let helper = try ShellCommandRunner.makeArgumentPrinter(in: folder)
    let dataRoot = folder.appendingPathComponent(#"Data 'root' "x" $PATH;y"#).path
    // A socket path stays within 103 bytes, so it is short and needs no folder.
    let socket = "/private/tmp/i1a run $a; 'b' \"c\"/agent.sock"
    let his = #"node "/private/tmp/x y/statusline.js" --label='a b' $HOME; echo "done""#
    let automation = Self.automation(
      statusLine: ClaudeStatusLine(command: his, padding: 2), helperPath: helper.path, dataRoot: dataRoot,
      socketPath: socket)
    let settings = try Self.settings(try Self.request(.claudePersonal, automation).arguments)

    let stop = try XCTUnwrap(try Self.hookCommands(settings)["Stop"])
    XCTAssertEqual(
      try ShellCommandRunner.run(stop),
      [helper.path] + HelperInvocation(
        subcommand: .hook, dataRoot: dataRoot, socketPath: socket, agent: Self.agent, event: "Stop").arguments)

    let statusLine = try XCTUnwrap(settings["statusLine"] as? [String: Any])
    let received = try ShellCommandRunner.run(try XCTUnwrap(statusLine["command"] as? String))
    XCTAssertEqual(received.last, his, "his command is one argument, byte for byte")
    XCTAssertEqual(received.suffix(2).first, "--")
    XCTAssertEqual(try HelperInvocation.parse(Array(received.dropFirst())).command, his)
    XCTAssertEqual(statusLine["padding"] as? Double, 2, "his padding is kept")
  }

  func testWithNoUserStatusLineTheHelperGetsNoCommand() throws {
    let settings = try Self.settings(try Self.request(.claudePersonal, Self.automation(statusLine: nil)).arguments)
    let statusLine = try XCTUnwrap(settings["statusLine"] as? [String: Any])
    let words = try ShellCommandRunner.arguments(of: try XCTUnwrap(statusLine["command"] as? String))
    XCTAssertFalse(words.contains("--"))
    XCTAssertNil(statusLine["padding"])
  }

  // MARK: Each part off with its setting (I15)

  /// ⟲ Messages off: no MCP server and no `permissions.allow` entries; the hooks and status line stay.
  func testMessagesOffRemovesTheServerAndItsPreApproval() throws {
    var parts = Self.everything
    parts.messages = false
    let arguments = try Self.request(.claudePersonal, Self.automation(parts: parts)).arguments
    XCTAssertFalse(arguments.contains("--mcp-config"))
    let settings = try Self.settings(arguments)
    XCTAssertNil(settings["permissions"])
    XCTAssertNotNil(settings["hooks"])
    XCTAssertNotNil(settings["statusLine"])
  }

  /// ⟲ A CLI version that may not be written to (A17) gets no MCP server — reads still run.
  func testWritesOffRemovesTheServerButKeepsTheReads() throws {
    var parts = Self.everything
    parts.writes = false
    let arguments = try Self.request(.claudePersonal, Self.automation(parts: parts)).arguments
    XCTAssertFalse(arguments.contains("--mcp-config"))
    let settings = try Self.settings(arguments)
    XCTAssertNil(settings["permissions"])
    XCTAssertNotNil(settings["hooks"])
    XCTAssertEqual(settings["promptSuggestionEnabled"] as? Bool, false)
  }

  /// ⟲ Settings ▸ "Use Claude's status line" off: CommandOS passes no status line, so his own runs as
  /// it always did.
  func testStatusLineOffPassesNoStatusLine() throws {
    var parts = Self.everything
    parts.statusLine = false
    let settings = try Self.settings(
      try Self.request(.claudePersonal, Self.automation(parts: parts, statusLine: ClaudeStatusLine(command: "x"))).arguments)
    XCTAssertNil(settings["statusLine"])
    XCTAssertNotNil(settings["hooks"])
  }

  /// ⟲ Hooks off: the one `--settings` carries no `hooks` key; the rest stays.
  func testHooksOffPassesNoHooks() throws {
    var parts = Self.everything
    parts.hooks = false
    let settings = try Self.settings(try Self.request(.claudePersonal, Self.automation(parts: parts)).arguments)
    XCTAssertNil(settings["hooks"])
    XCTAssertNotNil(settings["statusLine"])
    XCTAssertEqual(settings["theme"] as? String, "auto")
  }

  // MARK: Kickoff (A7)

  /// The kickoff is the last argument, after `--`, NUL bytes dropped.
  func testTheKickoffIsLastAfterTheSeparator() throws {
    let kickoff = "Corc handoff: CORC-READY 0011\nHandoff:\u{0} keep going"
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      var parts = Self.everything
      parts.writes = true
      let arguments = try Self.request(subscription, Self.automation(parts: parts, kickoff: kickoff)).arguments
      XCTAssertEqual(
        Array(arguments.suffix(2)), ["--", "Corc handoff: CORC-READY 0011\nHandoff: keep going"], "\(subscription)")
      XCTAssertEqual(arguments.filter { $0 == "--" }.count, 1)
    }
  }

  /// ⟲ review-f3 M6: a kickoff that names a handoff saved in the agent's handoffs folder gives Claude
  /// `--add-dir` for that folder, before the kickoff; an inline kickoff, or no kickoff, gives none.
  func testAKickoffThatNamesTheSavedHandoffAddsItsFolder() throws {
    let folder = "/private/tmp/fixtures/Application Support/CommandOS/agents/a/handoffs"
    let named = "Corc handoff: you are a fresh session.\nRead this file first: \(folder)/1-20261007-120000-000.md"
    let automation = AutomationLaunchArguments(
      agent: Self.agent, helperPath: Self.helperPath, dataRoot: Self.dataRoot, socketPath: Self.socketPath,
      parts: Self.everything, kickoff: named, handoffsFolder: folder)

    let arguments = try Self.request(.claudePersonal, automation).arguments

    let index = try XCTUnwrap(arguments.firstIndex(of: "--add-dir"))
    XCTAssertEqual(arguments[index + 1], folder)
    XCTAssertLessThan(index, try XCTUnwrap(arguments.firstIndex(of: "--")))
    for kickoff in ["Corc handoff: the handoff is inline", nil] {
      let inline = AutomationLaunchArguments(
        agent: Self.agent, helperPath: Self.helperPath, dataRoot: Self.dataRoot, socketPath: Self.socketPath,
        parts: Self.everything, kickoff: kickoff, handoffsFolder: folder)
      XCTAssertFalse(try Self.request(.claudePersonal, inline).arguments.contains("--add-dir"), "\(String(describing: kickoff))")
    }
  }

  /// ⟲ V1h V1b (Claude Code 2.1.295): `--` is load-bearing in the production argv — `--session-id`,
  /// `--model`, `--settings`, `--mcp-config`, `--add-dir`, `--`, the kickoff. Both `--mcp-config` and
  /// `--add-dir` take any number of values: without `--`, the first reads the kickoff as a config file and
  /// exits 1; the second silently takes it as one more folder, and the session starts with no prompt.
  func testTheSeparatorEndsEveryVariadicOptionBeforeTheKickoff() throws {
    let folder = "/private/tmp/fixtures/Application Support/CommandOS/agents/a/handoffs"
    let kickoff = "Corc handoff: you are a fresh session.\nRead this file first: \(folder)/1-20261007-120000-000.md"
    let automation = AutomationLaunchArguments(
      agent: Self.agent, helperPath: Self.helperPath, dataRoot: Self.dataRoot, socketPath: Self.socketPath,
      parts: Self.everything, kickoff: kickoff, handoffsFolder: folder)

    let arguments = try Self.request(.claudePersonal, automation, conversation: .new(sessionID: UUID())).arguments

    XCTAssertEqual(Array(arguments.suffix(2)), ["--", kickoff])
    let separator = try XCTUnwrap(arguments.firstIndex(of: "--"))
    XCTAssertEqual(separator, arguments.count - 2, "nothing between the separator and the kickoff")
    for option in ["--mcp-config", "--add-dir"] {
      let index = try XCTUnwrap(arguments.firstIndex(of: option), option)
      XCTAssertEqual(index + 2, arguments[(index + 1)...].firstIndex { $0.hasPrefix("--") }, "\(option) takes one value")
      XCTAssertLessThan(index, separator, option)
    }
  }

  /// ⟲ No kickoff into a CLI that may not be written to: the launch refuses, plainly.
  func testAKickoffNeedsWrites() throws {
    var parts = Self.everything
    parts.writes = false
    XCTAssertThrowsError(try Self.request(.claudePersonal, Self.automation(parts: parts, kickoff: "go"))) { error in
      XCTAssertEqual(error as? AutomationLaunchError, .kickoffNeedsWrites)
    }
    // CX7, I4: true both ways: Claude with a version Corc can't read, Codex with its typing off.
    XCTAssertEqual(
      AutomationLaunchError.kickoffNeedsWrites.errorDescription,
      "Corc can't type into this CLI here, so a fresh session can't start from a handoff.")
    XCTAssertThrowsError(try Self.request(.claudePersonal, Self.automation(kickoff: " \n"))) { error in
      XCTAssertEqual(error as? AutomationLaunchError, .emptyKickoff)
    }
  }

  /// ⟲ CX7, I4: with Codex typing off at a launch's planning, its kickoff is refused at the launch, even when the toggle went off
  /// between a Hand Off's choice of Codex and its launch: nothing starts a turn in that pane.
  func testACodexKickoffIsRefusedAtLaunchWithTheToggleOff() throws {
    var parts = Self.everything
    parts.writes = SignalSupport.automation(codexWritesEnabled: false).writeGate(provider: .codex, version: "0.164.0").isAllowed
    XCTAssertFalse(parts.writes)
    XCTAssertThrowsError(try Self.request(.codexPersonal, Self.automation(parts: parts, kickoff: "Corc handoff: go"))) { error in
      XCTAssertEqual(error as? AutomationLaunchError, .kickoffNeedsWrites)
    }
  }

  /// ⟲ A kickoff the CLI would read as a command — a slash command, a shell escape, a memory note, help,
  /// a file mention, or anything not starting with "CommandOS" — is refused, by `PromptLine`'s rule
  /// (review-i1a LOW-7).
  func testAKickoffThatIsACommandIsRefused() throws {
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      for kickoff in ["/clear", "!rm -rf x", "#remember", "?", "@file", " /clear", "Handoff: go"] {
        XCTAssertThrowsError(try Self.request(subscription, Self.automation(kickoff: kickoff)), kickoff) { error in
          XCTAssertEqual(
            error as? AutomationLaunchError, .unsafeKickoff(PromptLine.initialPromptProblem(kickoff)!), kickoff)
        }
      }
      XCTAssertNoThrow(try Self.request(subscription, Self.automation(kickoff: "Corc handoff: /etc and @x")))
    }
  }

  // MARK: Environment

  /// ⟲ `COMMANDOS_AGENT_SESSION` stays exactly as `AgentBannerEnvironment` sets it; the agent's id and
  /// generation are added after the inherited-environment removal, and the survey is off for Claude.
  func testTheAgentEnvironmentSitsBesideTheBannerMarker() throws {
    let banners = AgentBannerEnvironment.agent(canPostWaitingBanners: true, baseEnvironment: [:])
    let claude = try Self.request(.claudePersonal, Self.automation(), banners: banners)
    XCTAssertEqual(claude.environmentOverrides[AgentBannerEnvironment.markerVariable], "1")
    XCTAssertEqual(
      claude.protectedEnvironmentOverrides,
      [
        "COMMANDOS_AGENT_ID": Self.agent.agentID.description, "COMMANDOS_AGENT_GENERATION": "3",
        "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY": "1", "CLAUDE_CODE_NO_FLICKER": "1",
      ])
    let codex = try Self.request(.codexPersonal, Self.automation(), banners: banners)
    XCTAssertEqual(codex.environmentOverrides[AgentBannerEnvironment.markerVariable], "1")
    XCTAssertEqual(
      codex.protectedEnvironmentOverrides,
      ["COMMANDOS_AGENT_ID": Self.agent.agentID.description, "COMMANDOS_AGENT_GENERATION": "3"])
  }

  /// An inherited agent id (CommandOS started from one of its own agent panes) is always dropped: an
  /// agent gets its own, or none.
  func testAnInheritedAgentIdentityIsDropped() throws {
    for automation in [Self.automation(), nil] {
      let request = try Self.request(.claudePersonal, automation)
      XCTAssertTrue(request.removedEnvironmentPrefixes.contains("COMMANDOS_AGENT_ID"))
      XCTAssertTrue(request.removedEnvironmentPrefixes.contains("COMMANDOS_AGENT_GENERATION"))
      XCTAssertFalse(request.removedEnvironmentPrefixes.contains { AgentBannerEnvironment.markerVariable.hasPrefix($0) })
    }
  }

  // MARK: Codex

  /// ⟲ Codex never gets `notify` or a hook through `-c` (A20 + addendum), whatever is on.
  func testCodexNeverGetsNotifyOrHooks() throws {
    let arguments = try Self.request(.codexPersonal, Self.automation()).arguments
    let pairs = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-c" }.map(\.1)
    XCTAssertFalse(pairs.contains { $0.hasPrefix("notify") }, "\(pairs)")
    XCTAssertFalse(pairs.contains { $0.hasPrefix("hooks") }, "\(pairs)")
    XCTAssertFalse(arguments.contains("--settings"))
  }

  /// ⟲ Codex's MCP server waits for Codex writes (the C0b flag): with writes off, no `mcp_servers` key.
  func testCodexGetsNoMCPServerUntilWritesAreOn() throws {
    var parts = Self.everything
    parts.writes = false
    let off = try Self.request(.codexPersonal, Self.automation(parts: parts)).arguments
    XCTAssertFalse(off.contains { $0.hasPrefix("mcp_servers") }, "\(off)")
    let on = try Self.request(.codexPersonal, Self.automation()).arguments
    XCTAssertTrue(on.contains(#"mcp_servers.commandos.default_tools_approval_mode="approve""#), "\(on)")
  }

  /// Codex's argv, pinned: update check off, the notice hides, the MCP server with TOML-quoted argv.
  func testTheCodexArgvIsPinned() throws {
    let arguments = try Self.request(.codexPersonal, Self.automation(), conversation: .new(sessionID: UUID())).arguments
    let mcp = HelperInvocation(subcommand: .mcp, dataRoot: Self.dataRoot, socketPath: Self.socketPath, agent: Self.agent)
    XCTAssertEqual(
      arguments,
      [
        "-m", "opus", "-c", "check_for_update_on_startup=false",
        "-c", "notice.hide_rate_limit_model_nudge=true", "-c", "notice.hide_full_access_warning=true",
        "-c", "notice.hide_world_writable_warning=true",
        "-c", "mcp_servers.commandos.command=\"\(Self.helperPath)\"",
        "-c", "mcp_servers.commandos.args=[\(mcp.arguments.map { "\"\($0)\"" }.joined(separator: ","))]",
        "-c", #"mcp_servers.commandos.default_tools_approval_mode="approve""#,
      ])
  }

  /// ⟲ The notice hides only after their no-spend parse check passed on this binary.
  func testCodexNoticesWaitForTheirParseCheck() throws {
    var parts = Self.everything
    parts.codexNotices = false
    let arguments = try Self.request(.codexPersonal, Self.automation(parts: parts)).arguments
    XCTAssertFalse(arguments.contains { $0.hasPrefix("notice.") }, "\(arguments)")
  }

  func testTOMLStringsEscapeQuotesBackslashesAndControls() {
    XCTAssertEqual(TOMLString.quoted(#"a "b" \c"#), #""a \"b\" \\c""#)
    XCTAssertEqual(TOMLString.quoted("x\ny\u{7F}"), #""x\u000Ay\u007F""#)
  }
}
