import Foundation
import OrchestrationCore

/// One bounded usage probe: what to run, what to send, and how to tell it has answered.
public struct ProbeCommand: Sendable {
  public let executableURL: URL
  public let arguments: [String]
  public let environment: [String: String]
  /// A neutral folder (the app's support folder) — never a project, so no repo config applies.
  public let workingDirectory: URL
  /// Written to stdin at start. Stdin then stays open until `isAnswered` or the timeout.
  public let standardInput: Data
  /// True once stdout holds the answer; the runner then closes stdin so the CLI exits.
  public let isAnswered: @Sendable (Data) -> Bool
  public let timeout: TimeInterval

  public init(
    executableURL: URL, arguments: [String], environment: [String: String], workingDirectory: URL,
    standardInput: Data, timeout: TimeInterval, isAnswered: @escaping @Sendable (Data) -> Bool
  ) {
    self.executableURL = executableURL
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.standardInput = standardInput
    self.timeout = timeout
    self.isAnswered = isAnswered
  }

  /// Hard probe deadline (plan §3).
  public static let defaultTimeout: TimeInterval = 20
}

/// The probe child environment (A2): the app's real environment (PATH, HOME, …) minus everything
/// that would tie the probe to a host session, a git repo, or a different account, and minus every
/// API key, auth token and base URL (`BillingEnvironment`, PP2a): a probe answers for the
/// subscription, never for API credit or another endpoint.
public enum ProbeEnvironment {
  static let strippedPrefixes = ["GIT_", "CLAUDECODE", "CLAUDE_CODE_"]
  static let strippedNames: Set<String> = Set(["CLAUDE_CONFIG_DIR", "CODEX_HOME"]).union(BillingEnvironment.names)

  /// `accountOverrides` (the per-account config folder) are applied after the strip.
  public static func make(base: [String: String], accountOverrides: [String: String]) -> [String: String] {
    base
      .filter { key, _ in !strippedNames.contains(key) && !strippedPrefixes.contains { key.hasPrefix($0) } }
      .merging(accountOverrides) { _, account in account }
  }
}

/// Builds the Claude `get_usage` probe (A1, A2, A4).
public enum ClaudeUsageProbeCommand {
  /// A1: without these each poll runs SessionStart hooks and every MCP server (~8 s). With them the
  /// reply takes ~0.55 s. `--no-session-persistence` leaves no transcript. No prompt is ever sent,
  /// so no model turn runs.
  public static let arguments = [
    "-p",
    "--input-format", "stream-json",
    "--output-format", "stream-json",
    "--verbose",
    "--model", "haiku",
    "--settings", #"{"disableAllHooks":true}"#,
    "--strict-mcp-config",
    "--no-chrome",
    "--no-session-persistence",
  ]

  public static var request: Data {
    Data(
      (#"{"type":"control_request","request_id":"\#(ClaudeUsageParser.requestID)","#
        + #""request":{"subtype":"get_usage","skip_behaviors":true}}"# + "\n").utf8)
  }

  /// `defaultConfigDir` is Claude's own `~/.claude`: that account gets NO `CLAUDE_CONFIG_DIR`, or
  /// Claude reads a different Keychain entry and looks signed out (same rule as
  /// `AgentLaunchResolver`). Throws `.configDirMissing` for a folder that does not exist — the probe
  /// would create files in it (A4).
  public static func make(
    executablePath: String, configDir: String, defaultConfigDir: String?,
    baseEnvironment: [String: String], workingDirectory: URL,
    timeout: TimeInterval = ProbeCommand.defaultTimeout,
    directoryExists: (String) -> Bool = ProbeFileSystem.directoryExists
  ) throws(UsageFailure) -> ProbeCommand {
    guard directoryExists(configDir) else { throw .configDirMissing }
    let isDefault = defaultConfigDir.map { ProbeFileSystem.isSameFolder($0, configDir) } ?? false
    return ProbeCommand(
      executableURL: URL(fileURLWithPath: executablePath),
      arguments: arguments,
      environment: ProbeEnvironment.make(
        base: baseEnvironment, accountOverrides: isDefault ? [:] : ["CLAUDE_CONFIG_DIR": configDir]),
      workingDirectory: workingDirectory,
      standardInput: request,
      timeout: timeout,
      isAnswered: { ClaudeUsageParser.hasAnswer(in: $0) })
  }
}

/// Builds the Codex rate-limits probe: a fresh `app-server --stdio` per poll, never the managed
/// daemon (A6).
public enum CodexUsageProbeCommand {
  public static let arguments = ["app-server", "--stdio"]

  /// initialize → initialized → account/rateLimits/read, sent together; the server handles them in
  /// order. S0's live probe sent the same batch and got the reply in 1.21 s with a clean exit
  /// (docs/evidence/usage-contract-2026-09-28.md, S0.3).
  public static var requests: Data {
    let lines = [
      #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"commandos-usage","version":"1"}}}"#,
      #"{"jsonrpc":"2.0","method":"initialized"}"#,
      #"{"jsonrpc":"2.0","id":\#(CodexUsageParser.requestID),"method":"account/rateLimits/read"}"#,
    ]
    return Data((lines.joined(separator: "\n") + "\n").utf8)
  }

  /// Throws `.configDirMissing` for a `CODEX_HOME` that does not exist.
  public static func make(
    executablePath: String, codexHome: String, baseEnvironment: [String: String], workingDirectory: URL,
    timeout: TimeInterval = ProbeCommand.defaultTimeout,
    directoryExists: (String) -> Bool = ProbeFileSystem.directoryExists
  ) throws(UsageFailure) -> ProbeCommand {
    guard directoryExists(codexHome) else { throw .configDirMissing }
    return ProbeCommand(
      executableURL: URL(fileURLWithPath: executablePath),
      arguments: arguments,
      environment: ProbeEnvironment.make(base: baseEnvironment, accountOverrides: ["CODEX_HOME": codexHome]),
      workingDirectory: workingDirectory,
      standardInput: requests,
      timeout: timeout,
      isAnswered: { CodexUsageParser.hasAnswer(in: $0) })
  }
}

public enum ProbeFileSystem {
  public static func directoryExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// Same folder by canonical spelling (trailing slash, `.`/`..`) — no filesystem access.
  static func isSameFolder(_ lhs: String, _ rhs: String) -> Bool {
    URL(fileURLWithPath: lhs).standardizedFileURL.path == URL(fileURLWithPath: rhs).standardizedFileURL.path
  }
}
