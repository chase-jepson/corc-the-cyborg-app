import Foundation
import SessionAllocation

/// The pinned headless Claude command for an audit (plan §3.4, A2, A3, C6, O3, O6). The argv is the
/// one PB0 proved on Claude Code 2.1.286 (`docs/evidence/playbooks-cli-probe-2026-10-01.md`):
/// read-only tools only, `dontAsk`, no MCP, no Chrome, no transcript, `--restricted` (it ignores
/// user, project and local settings, so no plugins, hooks or LSP load, and confines the file tools
/// to the working folder), and a settings object that turns hooks and memory off.
public enum ClaudeAuditCommand {
  /// Minor versions whose argv PB0 proved. A patch inside one runs, because every run's init
  /// attestation must pass; any other version refuses until its argv is re-proved and pinned (C6).
  public static let pinnedMinorVersions = [AuditCLIMinorVersion(major: 2, minor: 1)]
  /// The positive tool set (A2): no write tool, no Bash, no web.
  public static let allowedTools = ["Read", "Grep", "Glob"]
  /// Hooks off; auto-memory and auto-dream off (O4). Claude drops a schema-invalid object SILENTLY
  /// (PB0 C4b), so this string is a constant with a test that decodes it and checks every value's
  /// type.
  public static let settings = #"{"disableAllHooks":true,"autoMemoryEnabled":false,"autoDreamEnabled":false}"#
  /// A runaway backstop under the time limit. PB0 C5 proved the (hidden) flag: a run that reaches it
  /// ends `error_max_turns` with no report.
  public static let maxTurns = 300

  /// The pinned argv after the executable. The prompt is never here: it goes on stdin.
  public static func arguments(model: String) -> [String] {
    [
      "-p",
      "--output-format", "stream-json",
      "--verbose",
      "--model", model,
      "--tools", allowedTools.joined(separator: ","),
      "--permission-mode", "dontAsk",
      "--strict-mcp-config",
      "--no-chrome",
      "--no-session-persistence",
      "--restricted",
      "--settings", settings,
      "--max-turns", String(maxTurns),
    ]
  }

  static func make(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?
  ) throws(AuditCommandError) -> AuditCommand {
    let executable = request.account.executablePath
    guard executable.hasPrefix("/") else { throw .executableNotAbsolute(executable) }
    try checkPinned(request.reportedVersion)
    if let problem = modelProblem(request.model) { throw problem }
    guard request.launchDirectory.isFileURL, request.launchDirectory.path.hasPrefix("/") else {
      throw .launchDirectoryNotAbsolute(request.launchDirectory.path)
    }
    guard let workingDirectory = realPath(request.launchDirectory.path) else {
      throw .launchDirectoryMissing(request.launchDirectory.path)
    }
    guard request.timeLimit > 0, request.timeLimit.isFinite else { throw .invalidTimeLimit }
    guard !request.prompt.isEmpty else { throw .emptyPrompt }
    let configHome = request.account.configHome
    guard directoryExists(configHome) else { throw .configHomeMissing(configHome) }
    let environment = try AuditEnvironment.claude(
      base: request.baseEnvironment, configHome: configHome,
      defaultConfigHome: request.defaultClaudeConfigHome, launchDirectory: URL(fileURLWithPath: workingDirectory),
      runTag: request.environmentTag)
    return AuditCommand(
      provider: .claude,
      executableURL: URL(fileURLWithPath: executable),
      arguments: arguments(model: request.model),
      environment: environment,
      workingDirectory: URL(fileURLWithPath: workingDirectory),
      prompt: request.prompt,
      timeLimit: request.timeLimit,
      attestation: .claudeInit(
        ClaudeInitExpectation(
          model: request.model, tools: Set(allowedTools), pinnedMinorVersions: pinnedMinorVersions,
          workingDirectory: workingDirectory)))
  }

  /// Refuses a version that does not read as `x.y.z`, or whose minor is not pinned.
  static func checkPinned(_ reported: String) throws(AuditCommandError) {
    guard let version = AuditCLIVersion(reported: reported) else { throw .unreadableVersion(reported) }
    guard pinnedMinorVersions.contains(version.minorVersion) else {
      throw .versionNotPinned(.claude, version.description)
    }
  }

  /// The model must be a plain resolved name (`AuditModelName`).
  static func modelProblem(_ model: String) -> AuditCommandError? {
    AuditModelName.problem(model)
  }
}
