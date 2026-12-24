import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation

/// What Corc adds to one agent launch for its automation (core-three plan §3.6, the one owner of
/// launch-arg injection). Pure: the App gathers the facts (the agent's generation, the helper's path,
/// the data folder and socket, the settings, the CLI's write gate, the user's status line), and
/// `AgentLaunchResolver` places what this builds into the launch.
///
/// - Claude: ONE `--settings` JSON that keeps `theme` and adds the hooks of §3.3, the status line
///   chaining the user's own command, `promptSuggestionEnabled:false` and — with messages on —
///   `permissions.allow` with the five exact tool names (A21; never a wildcard, never `--allowedTools`);
///   `--mcp-config` with the `commandos` stdio server (never `--strict-mcp-config`); the feedback survey
///   off by environment. Never `autoContinueAtUsageLimit` (fold A).
/// - Codex: `notice.*` hides once the no-spend parse check passed; the MCP server only with Codex
///   writes on (C0b, A20); `-p corc-message-tools` beside it when Corc's file is in place (CX2,
///   `CodexMessageToolsProfile`). Never `notify`, never `-c hooks.*`.
/// - Both: `COMMANDOS_AGENT_ID` and `COMMANDOS_AGENT_GENERATION`, beside the `COMMANDOS_AGENT_SESSION`
///   that `AgentBannerEnvironment` sets unchanged.
///
/// Every helper command line comes from AgentBridgeCore's `HelperInvocation` (never a copy of its
/// format) and carries the data root and the socket (I27); hook and status-line commands are POSIX
/// single-quoted shell strings (I29).
public struct AutomationLaunchArguments: Sendable, Equatable {
  public static let agentIDVariable = "COMMANDOS_AGENT_ID"
  public static let generationVariable = "COMMANDOS_AGENT_GENERATION"
  /// Claude's feedback survey takes a single digit typed at its prompt (C0 dialog inventory).
  public static let feedbackSurveyOffVariable = "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"
  /// The Claude hook events Corc reads (§3.3 table, A4).
  public static let claudeHookEvents = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification",
    "PreCompact", "PostCompact", "Stop", "StopFailure", "SessionEnd",
  ]
  /// The team's hook events (cl5a), registered only on a Claude version at or past the lowest proven to take them
  /// (`Parts.teamHooks`): a teammate that goes idle, stops or is interrupted makes Claude start a lead turn with no
  /// hook of its own (V1o F6), and these two lines are the only word of it in time. The helper prints nothing for
  /// them either: on stdout a decision could keep a teammate from going idle or a sub-agent working (review-cl5d L4).
  public static let claudeTeamHookEvents = ["TeammateIdle", "SubagentStop"]
  /// Codex's dialog hides (§3.6; values parse on 0.157.1, their effect is OWED to C0b-6). On 0.164.0
  /// `hide_full_access_warning` has no reader left: "Enable full access?" shows with it on. Harmless, and an older CLI
  /// still reads it (`docs/evidence/codex-0164-recheck-2026-11-02.md`).
  public static let codexNoticeKeys = [
    "notice.hide_rate_limit_model_nudge", "notice.hide_full_access_warning", "notice.hide_world_writable_warning",
  ]
  /// Codex's approval mode for the `commandos` tools once Codex writes are on (A21).
  public static let codexToolsApprovalMode = "approve"

  /// Which parts this launch gets. Each turns off with its setting, its gate or a missing consumer (I15);
  /// `forLaunch` decides them.
  public struct Parts: Sendable, Equatable {
    /// Claude: the hooks of §3.3.
    public var hooks: Bool
    /// Claude, with `hooks`: the team's hooks too (`claudeTeamHookEvents`), on a version at or past the lowest proven
    /// to take them in `--settings` and run every other hook still (`SignalSupport.teamHookMinimumVersion`; review-cl5d
    /// LOW-4). A version that rejected an unknown event name would drop every Corc hook and the fullscreen pin
    /// with it: no hook, no first turn end, no write.
    public var teamHooks: Bool
    /// Claude: the status line chain (Settings ▸ "Use Claude's status line", PF5).
    public var statusLine: Bool
    /// The `commandos` MCP server and its pre-approval (Settings ▸ Messages).
    public var messages: Bool
    /// The write gate allows the CLI's version (A17: every Claude version Corc can read) — for Codex, also Codex
    /// writes are on (A20).
    /// Off: no MCP server and no kickoff; reads (hooks, status line) still run.
    public var writes: Bool
    /// Codex: the `notice.*` keys passed the no-spend parse check on this binary.
    public var codexNotices: Bool
    /// The five tools are pre-approved by exact name. False when the user's own setup may already have an
    /// MCP server named `commandos` (MED-4, fail closed): the agent then asks before each tool.
    public var preApprovesTools: Bool
    /// Codex: Corc's file is in place for this launch (state `ours`, `CodexMessageToolsProfileStore.prepareLaunch`).
    public var codexProfile: Bool

    public init(
      hooks: Bool, teamHooks: Bool = false, statusLine: Bool, messages: Bool, writes: Bool, codexNotices: Bool,
      preApprovesTools: Bool = true, codexProfile: Bool = false
    ) {
      self.hooks = hooks
      self.teamHooks = teamHooks
      self.statusLine = statusLine
      self.messages = messages
      self.writes = writes
      self.codexNotices = codexNotices
      self.preApprovesTools = preApprovesTools
      self.codexProfile = codexProfile
    }

    /// The MCP server runs only when messages are on and writes are allowed.
    public var mcpServer: Bool { messages && writes }

    /// Its tools are pre-approved: the server runs and no user server may share its name.
    public var toolsPreApproved: Bool { mcpServer && preApprovesTools }

    /// `-p` goes only beside the server: a launch without the tools is a plain run, as it was before the file.
    public var passesCodexProfile: Bool { mcpServer && codexProfile }
  }

  public let agent: AgentRef
  /// `Contents/Helpers/commandos-agent` inside the app.
  public let helperPath: String
  /// Corc's data folder (the Debug override included).
  public let dataRoot: String
  /// The bridge socket for that data folder (`AgentDataLayout.bridgeSocketPath`).
  public let socketPath: String
  public let parts: Parts
  /// The user's effective status line for this launch (`ClaudeStatusLineResolver`); nil: he has none.
  public let userStatusLine: ClaudeStatusLine?
  /// A successor's first prompt (A7), the last argument after `--`. Needs `parts.writes`.
  public let kickoff: String?
  /// The agent's handoffs folder when the kickoff names a handoff saved there (over 24 KB, §3.8):
  /// Claude gets `--add-dir` for it, so the hidden successor reads the file without a permission prompt
  /// nobody sees (review-f3 M6).
  public let handoffsFolder: String?

  public init(
    agent: AgentRef, helperPath: String, dataRoot: String, socketPath: String, parts: Parts,
    userStatusLine: ClaudeStatusLine? = nil, kickoff: String? = nil, handoffsFolder: String? = nil
  ) {
    self.agent = agent
    self.helperPath = helperPath
    self.dataRoot = dataRoot
    self.socketPath = socketPath
    self.parts = parts
    self.userStatusLine = userStatusLine
    self.kickoff = kickoff
    self.handoffsFolder = handoffsFolder.flatMap { folder in kickoff?.contains(folder) == true ? folder : nil }
  }

  // MARK: Claude

  /// `--settings <json>` (one, keeping `theme`), then `--mcp-config <json>` when the MCP server runs, then
  /// `--add-dir <handoffs folder>` when the kickoff names a saved handoff.
  public func claudeArguments(theme: [String: Any]) -> [String] {
    var arguments = ["--settings", Self.json(claudeSettings(theme: theme))]
    if parts.mcpServer { arguments += ["--mcp-config", Self.json(claudeMCPConfig)] }
    if let handoffsFolder { arguments += ["--add-dir", handoffsFolder] }
    return arguments
  }

  /// The one `--settings` object: `theme`'s keys, then Corc's.
  func claudeSettings(theme: [String: Any]) -> [String: Any] {
    var settings: [String: Any] = theme
    if parts.hooks {
      let events = Self.claudeHookEvents + (parts.teamHooks ? Self.claudeTeamHookEvents : [])
      settings["hooks"] = Dictionary(uniqueKeysWithValues: events.map { event in
        (event, [["hooks": [["type": "command", "command": shellCommand(.hook, event: event)]]]])
      })
    }
    if parts.statusLine {
      var statusLine: [String: Any] = [
        "type": "command", "command": shellCommand(.statusline, command: userStatusLine?.command),
      ]
      if let padding = userStatusLine?.padding { statusLine["padding"] = padding }
      settings["statusLine"] = statusLine
    }
    settings["promptSuggestionEnabled"] = false
    if parts.toolsPreApproved {
      settings["permissions"] = ["allow": BridgeTool.allCases.map(\.qualifiedName)]
    }
    return settings
  }

  /// `{"mcpServers": {"commandos": {"command": …, "args": […]}}}` — argv arrays, no shell.
  var claudeMCPConfig: [String: Any] {
    ["mcpServers": [BridgeTool.serverName: ["command": helperPath, "args": invocation(.mcp).arguments]]]
  }

  // MARK: Codex

  /// What a Codex launch adds: the notice hides after their parse check, and the MCP server after C0b, as `-c`
  /// pairs. Never `notify`, never a hook.
  ///
  /// With Corc's file in place (`parts.passesCodexProfile`), `-p corc-message-tools` and `….enabled=true` too: the
  /// file's stub keeps Codex's `/recap` and thread title working (`CodexMessageToolsProfile`, CT-111). Every other launch
  /// gets the plain `-c` form, where a recap's and a title's temporary thread replaces the whole `mcp_servers` table,
  /// which drops these keys ("invalid transport"): the tools work and those two don't (lane-cx4,
  /// docs/evidence/codex-0161-recap-and-threads-2026-10-09.md; CX1 for the title).
  public var codexArguments: [String] {
    var pairs: [String] = []
    if parts.codexNotices { pairs += Self.codexNoticeKeys.map { "\($0)=true" } }
    if parts.mcpServer {
      let server = "mcp_servers.\(BridgeTool.serverName)"
      pairs += [
        "\(server).command=\(TOMLString.quoted(helperPath))",
        "\(server).args=[\(invocation(.mcp).arguments.map(TOMLString.quoted).joined(separator: ","))]",
      ]
      if parts.toolsPreApproved {
        pairs.append("\(server).default_tools_approval_mode=\(TOMLString.quoted(Self.codexToolsApprovalMode))")
      }
      if parts.passesCodexProfile { pairs.append("\(server).enabled=true") }
    }
    let profile = parts.passesCodexProfile ? ["-p", CodexMessageToolsProfile.profileName] : []
    return profile + pairs.flatMap { ["-c", $0] }
  }

  // MARK: Both

  /// Set after the inherited-environment removal (`SessionLaunchRequest.protectedEnvironmentOverrides`),
  /// so an inherited value never survives and a removed prefix never drops one of these.
  public func environment(for provider: Provider) -> [String: String] {
    var environment = [
      Self.agentIDVariable: agent.agentID.description,
      Self.generationVariable: agent.generation.description,
    ]
    if provider == .claude { environment[Self.feedbackSurveyOffVariable] = "1" }
    return environment
  }

  /// `-- <kickoff>`, the last arguments of the launch, NUL bytes dropped; empty without a kickoff. The
  /// `--` is load-bearing (V1h V1b): `--mcp-config` and `--add-dir` before it take any number of values,
  /// so without it Claude reads the kickoff as an MCP config file (exit 1) or, silently, as a folder.
  public var kickoffArguments: [String] {
    guard let kickoff else { return [] }
    return ["--", kickoff.replacingOccurrences(of: "\u{0}", with: "")]
  }

  // MARK: Helper command lines

  func invocation(_ subcommand: HelperSubcommand, event: String? = nil, command: String? = nil) -> HelperInvocation {
    HelperInvocation(
      subcommand: subcommand, dataRoot: dataRoot, socketPath: socketPath, agent: agent, event: event, command: command)
  }

  func shellCommand(_ subcommand: HelperSubcommand, event: String? = nil, command: String? = nil) -> String {
    invocation(subcommand, event: event, command: command).shellCommand(helperPath: helperPath)
  }

  /// Sorted keys, slashes kept: the same facts always make the same argument.
  static func json(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
      ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
  }
}

/// Why an automation launch can't start as asked.
public enum AutomationLaunchError: Error, Equatable, Sendable, LocalizedError {
  /// A successor's kickoff on a launch with no writes: for Claude, one whose CLI version Corc couldn't read (every
  /// version it can read is written to, Chase's 2026-10-23 ruling); for Codex, before its writes are on (A20).
  case kickoffNeedsWrites
  /// The kickoff is empty.
  case emptyKickoff
  /// The kickoff doesn't start as `PromptLine`'s rules ask: the CLI would read a command, not a handoff.
  case unsafeKickoff(PromptLineError)

  public var errorDescription: String? {
    switch self {
    case .kickoffNeedsWrites: "Corc can't type into this CLI here, so a fresh session can't start from a handoff."
    case .emptyKickoff: "The fresh session has no handoff to start from."
    case .unsafeKickoff: "The fresh session's first prompt isn't a Corc handoff, so it was not started."
    }
  }
}

/// TOML basic strings for Codex's `-c` values: quotes and backslashes escaped, control characters as
/// `\uXXXX`.
enum TOMLString {
  static func quoted(_ value: String) -> String {
    var result = "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": result += "\\\""
      case "\\": result += "\\\\"
      case _ where scalar.value < 0x20 || scalar.value == 0x7F:
        result += String(format: "\\u%04X", scalar.value)
      default: result.unicodeScalars.append(scalar)
      }
    }
    return result + "\""
  }
}
