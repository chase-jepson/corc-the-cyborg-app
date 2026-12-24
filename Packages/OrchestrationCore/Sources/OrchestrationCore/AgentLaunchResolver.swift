import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionPaneCore

/// Fail-closed resolution errors. Never silently substitute a value — an unsupported combo or missing
/// input surfaces here instead of launching with a guessed path or unisolated config home.
public enum AgentLaunchError: Error, Equatable, Sendable {
  case unsupportedSubscription(Subscription)
  case missingExecutablePath(Provider)
  case emptyModel
  case emptyProjectDirectory
}

/// Pure resolver: subscription + model + project directory -> the `SessionLaunchRequest` that reuses
/// SessionPaneCore's proven launch plumbing (WS-B) to run a REAL claude/codex CLI in place of a shell.
/// No I/O — never spawns a process, never touches the filesystem.
public struct AgentLaunchResolver: Sendable {
  /// Dropped from every agent's environment (see `SessionLaunchRequest.removedEnvironmentPrefixes`):
  /// `GIT_`, plus the markers a HOST agent session leaves in the app's environment when the app was
  /// started from one (live QA 2026-09-27). Left in, a new agent thinks it is a child of that session:
  /// it inherits its messaging socket + token, its effort level, VS Code's git askpass hooks and the
  /// Codex companion / sandbox state. `TERM_PROGRAM(_VERSION)` goes too — the agent runs in a
  /// Corc pane, not the host's terminal, and "vscode" there turns on VS Code-only behavior.
  /// Nothing a CLI needs starts with these (PATH, HOME, LANG, SSH_AUTH_SOCK, TERM all stay);
  /// `CLAUDE_CONFIG_DIR` and `CODEX_HOME` are deliberately not matched. A playbook run's tag
  /// (`auditRunTagVariable`) goes too.
  public static let removedEnvironmentPrefixes = [
    "GIT_",
    "CLAUDECODE", "CLAUDE_CODE_", "CLAUDE_EFFORT", "CLAUDE_PID", "CLAUDE_PLUGIN_", "AI_AGENT",
    "NoDefaultCurrentDirectoryInExePath",
    "VSCODE_", "TERM_PROGRAM",
    "CODEX_COMPANION_", "CODEX_SANDBOX", "CODEX_THREAD_ID",
    auditRunTagVariable,
    // An inherited agent identity (Corc started from one of its own agent panes): Corc sets
    // the agent's own after the removal (`AutomationLaunchArguments.environment`), or none at all.
    AutomationLaunchArguments.agentIDVariable, AutomationLaunchArguments.generationVariable,
  ]
  /// A playbook audit's environment tag (PlaybookRunner's `AuditEnvironment`, PP3): the launch sweep
  /// after a crash kills every process that carries a run's tag. Only that run's audit CLI is
  /// started with it; no pane ever gets it, not even from an app that inherited one.
  public static let auditRunTagVariable = "COMMANDOS_AUDIT_RUN"
  /// Set to the launch folder for an Own-copy launch only (`setsWorkingDirectory`): the app's own
  /// PWD would otherwise tell the agent's tools it is in the main folder. A Your-folder launch keeps
  /// the inherited PWD exactly as before — Claude finds a conversation's transcript by the folder it
  /// was saved under, and a differently spelled PWD could miss it.
  public static let workingDirectoryVariable = "PWD"

  private let toolchain: AgentToolchain

  public init(toolchain: AgentToolchain) {
    self.toolchain = toolchain
  }

  /// `conversation` adds the CLI's conversation flags (see `AgentConversationLaunch`); nil launches
  /// with none. `setsWorkingDirectory`: set PWD to `projectDirectory` (Own-copy launches).
  /// `codexWithoutDaemon`: add `--no-daemon` to a Codex launch — only when the installed CLI offers it
  /// (see `CodexCLIHelp`); older CLIs refuse the flag. `banners`: what quiets Claude's own banners for
  /// this agent (`AgentBannerEnvironment.agent`). `automation`: what Corc's automation adds
  /// (`AutomationLaunchArguments`, core-three §3.6); nil launches without it (theme only). Neither has
  /// a default, so no launch path can skip deciding.
  ///
  /// `permissionMode`: a rotation's fresh session keeps its predecessor's (Q119); Claude only, and only a mode in
  /// `carriedClaudePermissionModes` — any other launches in the owner's default, as before. `codexEffort`: the same for a
  /// Codex session's reasoning effort (CX8); Codex only, and only a word `codexEffortArguments` takes. `codexPermissions`: its permission mode (Q119), only the words
  /// `codexPermissionArguments` takes. A Codex launch passes no approval or sandbox flag of its own, so nothing conflicts: `-c` is over the account's and the profile's settings.
  public func resolve(
    subscription: Subscription, model: String, projectDirectory: String,
    conversation: AgentConversationLaunch? = nil, setsWorkingDirectory: Bool = false,
    codexWithoutDaemon: Bool = false, banners: AgentBannerEnvironment, automation: AutomationLaunchArguments?,
    permissionMode: String? = nil, codexEffort: String? = nil, codexPermissions: CodexPermissions? = nil
  ) throws -> SessionLaunchRequest {
    let workingDirectory = setsWorkingDirectory ? [Self.workingDirectoryVariable: projectDirectory] : [:]
    let overrides = workingDirectory.merging(banners.overrides) { launch, _ in launch }
    let removedPrefixes = Self.removedEnvironmentPrefixes + banners.removedPrefixes
    let protected = (automation?.environment(for: subscription.provider) ?? [:])
      .merging(Self.rendererEnvironment(for: subscription.provider)) { _, renderer in renderer }
    guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AgentLaunchError.emptyModel
    }
    guard !projectDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AgentLaunchError.emptyProjectDirectory
    }
    if let kickoff = automation?.kickoff {
      guard automation?.parts.writes == true else { throw AutomationLaunchError.kickoffNeedsWrites }
      guard !kickoff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw AutomationLaunchError.emptyKickoff
      }
      // The CLI reads it as typed input: a leading `/` would run a slash command (review-i1a LOW-7).
      if let problem = PromptLine.initialPromptProblem(kickoff) { throw AutomationLaunchError.unsafeKickoff(problem) }
    }
    let kickoff = automation?.kickoffArguments ?? []

    switch subscription.provider {
    case .claude:
      guard !toolchain.claudeExecutablePath.isEmpty else {
        throw AgentLaunchError.missingExecutablePath(.claude)
      }
      guard let configDir = toolchain.claudeConfigDirByWorkspace[subscription.workspace] else {
        throw AgentLaunchError.unsupportedSubscription(subscription)
      }
      // The default home launches with no CLAUDE_CONFIG_DIR at all — not even an inherited one —
      // or Claude reads it as logged out (see `AgentToolchain.claudeDefaultConfigDir`).
      let isDefaultHome = toolchain.claudeDefaultConfigDir.map { Self.isSameFolder($0, configDir) } ?? false
      let configDirVariable = toolchain.claudeConfigDirEnvironmentVariable
      return SessionLaunchRequest(
        commandName: "claude",
        configuredExecutablePath: toolchain.claudeExecutablePath,
        arguments: claudeConversationArguments(conversation) + ["--model", model]
          + Self.claudePermissionModeArguments(permissionMode)
          + (automation?.claudeArguments(theme: Self.claudeThemeSettings) ?? Self.claudeThemeArguments) + kickoff,
        projectDirectory: projectDirectory,
        environmentOverrides: isDefaultHome
          ? overrides
          : overrides.merging([configDirVariable: configDir]) { _, account in account },
        removedEnvironmentPrefixes: removedPrefixes + (isDefaultHome ? [configDirVariable] : []),
        protectedEnvironmentOverrides: protected)

    case .codex:
      guard !toolchain.codexExecutablePath.isEmpty else {
        throw AgentLaunchError.missingExecutablePath(.codex)
      }
      guard let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace] else {
        throw AgentLaunchError.unsupportedSubscription(subscription)
      }
      return SessionLaunchRequest(
        commandName: "codex",
        configuredExecutablePath: toolchain.codexExecutablePath,
        arguments: codexConversationArguments(conversation)
          + (codexWithoutDaemon ? [CodexCLIHelp.noDaemonFlag] : []) + ["-m", model] + Self.codexUpdateCheckOffArguments
          + Self.codexEffortArguments(codexEffort) + Self.codexPermissionArguments(codexPermissions)
          + (automation?.codexArguments ?? []) + kickoff,
        projectDirectory: projectDirectory,
        environmentOverrides: overrides.merging(
          [toolchain.codexHomeEnvironmentVariable: codexHome]) { _, account in account },
        removedEnvironmentPrefixes: removedPrefixes,
        protectedEnvironmentOverrides: protected)
    }
  }

  /// The permission modes a rotation's fresh session keeps (Chase's Q119, 2026-10-12): the words Claude Code
  /// 2.1.300's `--permission-mode` takes (acceptEdits, auto, bypassPermissions, manual, dontAsk, plan; "default"
  /// still parses, the hooks' word for manual). bypassPermissions too (Chase, 2026-10-15): the rotation passes it
  /// only to the same account, which has accepted Claude's bypass warning (`RotationRun.launchSettings`). The CLI
  /// exits on a word it does not take, so any other launches as before.
  public static let carriedClaudePermissionModes: Set<String> = [
    "default", "manual", "acceptEdits", "plan", "auto", "dontAsk", "bypassPermissions",
  ]

  /// `--permission-mode <mode>` for a mode in `carriedClaudePermissionModes`; nothing for any other, or none.
  static func claudePermissionModeArguments(_ mode: String?) -> [String] {
    guard let mode, carriedClaudePermissionModes.contains(mode) else { return [] }
    return ["--permission-mode", mode]
  }

  /// Claude Code 2.1.300 picks its renderer per account (a server-side gate decides when nothing is set);
  /// `CLAUDE_CODE_NO_FLICKER=1` forces the fullscreen view (alternate screen). Corc always opens
  /// Claude in it (Chase 2026-10-14, "Always fullscreen"): the paste check reads Claude's input box on the
  /// alternate screen, and the classic renderer has none (docs/evidence/v1k-claude-2-1-300-2026-10-14.md,
  /// K7). A protected override, so it beats the `CLAUDE_CODE_` removal and the owner's own login value.
  public static let claudeFullscreenVariable = "CLAUDE_CODE_NO_FLICKER"

  /// The renderer pin for one provider's agent launch: Claude only. Every agent launch (new, resume,
  /// rotation successor) goes through `resolve`, so none can skip it. A sign-in pane, a version or
  /// probe call, a playbook audit and a shell pane build their own requests and never get it.
  static func rendererEnvironment(for provider: Provider) -> [String: String] {
    provider == .claude ? [claudeFullscreenVariable: "1"] : [:]
  }

  /// Claude Code's "auto" theme for every Claude launch (themes plan §9, TH4a evidence in
  /// docs/evidence/claude-theme-probe-2026-09-30.md): Claude reads the pane's background (`OSC 11`)
  /// and re-reads it when the terminal reports a theme switch (mode 2031), so its text stays readable
  /// in every Corc theme. `--settings` adds settings over the user's own; one key, so nothing else
  /// changes. An unknown value does not block a launch (Claude ignores it), so a future Claude without
  /// "auto" still starts.
  public static let claudeThemeArguments = ["--settings", AutomationLaunchArguments.json(claudeThemeSettings)]
  /// The same key as an object, for the one `--settings` JSON an automation launch builds around it.
  /// It also carries the fullscreen pin as an `env` block (`claudeFullscreenSettingsEnvironment`).
  public static var claudeThemeSettings: [String: Any] { ["theme": "auto", "env": claudeFullscreenSettingsEnvironment] }

  /// The same pin inside Corc's own `--settings`: Claude's user, project and local settings files may
  /// carry an `env` block with `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN` or `CLAUDE_CODE_NO_FLICKER` "0",
  /// and those beat the process environment; flag settings outrank those files. `/tui default` restarts
  /// the session with the same `--settings`, so it stays fullscreen. Claude's screen reader mode is left
  /// alone: it still switches a session to the classic view.
  public static let claudeFullscreenSettingsEnvironment = [
    claudeFullscreenVariable: "1", "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "0",
  ]

  /// Codex's update check off for every Codex launch (R10, Chase 2026-10-02): its "Update available"
  /// dialog would otherwise take the first keys typed into the pane, and its first option upgrades
  /// Codex. The playbook audit's argv sets the same key. `ConfigToml` in codex-cli 0.157.1 lists it
  /// (so it is never an "unrecognized configuration setting"), and `codex resume` takes `-c` too.
  public static let codexUpdateCheckOffArguments = ["-c", "check_for_update_on_startup=false"]

  /// `-c model_reasoning_effort="low"` for an effort a rollout named. The word comes from a file, and a new one may come with any
  /// version: only lowercase letters, digits, `_` and `-`, up to 32, can't leave its quotes or turn into a flag. Any other launches on the account's default.
  public static func codexEffortArguments(_ effort: String?) -> [String] {
    guard let effort, (1...32).contains(effort.utf8.count),
      effort.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 }),
      effort.utf8.first.map({ (97...122).contains($0) }) == true
    else { return [] }
    return ["-c", "model_reasoning_effort=\"\(effort)\""]
  }

  /// `-c approval_policy="on-request" -c sandbox_mode="workspace-write"`: exact words only, asked again here, as `CodexPermissions` holds them: a word the CLI refuses would stop the launch.
  public static func codexPermissionArguments(_ permissions: CodexPermissions?) -> [String] {
    var arguments: [String] = []
    if let word = permissions?.approvalPolicy, CodexPermissions.approvalWords.contains(word) {
      arguments += ["-c", "approval_policy=\"\(word)\""]
    }
    if let word = permissions?.sandboxMode, CodexPermissions.sandboxWords.contains(word) {
      arguments += ["-c", "sandbox_mode=\"\(word)\""]
    }
    return arguments
  }

  /// Same folder by canonical spelling (trailing slash, `//`, `.` and `..` steps) — no filesystem access.
  static func isSameFolder(_ lhs: String, _ rhs: String) -> Bool {
    URL(fileURLWithPath: lhs).standardizedFileURL.path == URL(fileURLWithPath: rhs).standardizedFileURL.path
  }

  /// `claude --session-id <uuid>` for a new conversation (lowercased, the form Claude writes), or
  /// `claude --resume <id>`.
  private func claudeConversationArguments(_ conversation: AgentConversationLaunch?) -> [String] {
    switch conversation {
    case .new(let sessionID): ["--session-id", sessionID.uuidString.lowercased()]
    case .resume(let sessionID): ["--resume", sessionID]
    case nil: []
    }
  }

  /// `codex resume <id>` to continue; a new Codex conversation takes no id (none exists at launch).
  private func codexConversationArguments(_ conversation: AgentConversationLaunch?) -> [String] {
    switch conversation {
    case .resume(let sessionID): ["resume", sessionID]
    case .new, nil: []
    }
  }
}
