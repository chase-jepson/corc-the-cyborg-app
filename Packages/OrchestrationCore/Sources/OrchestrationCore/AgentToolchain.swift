import SessionAllocation

/// This machine's agent binaries and per-subscription config-home overrides — the only facts
/// `AgentLaunchResolver` needs, and the only I/O-free ones. The app layer builds the real instance
/// (App/Sources/Orchestration/AgentToolchainConfiguration.swift) from this machine's actual paths;
/// tests build fixtures. No filesystem or environment access happens here — pure data.
public struct AgentToolchain: Sendable, Equatable {
  public let claudeExecutablePath: String
  public let claudeConfigDirEnvironmentVariable: String
  /// Per-workspace config-home override for claude. A workspace with no entry here is unsupported —
  /// `AgentLaunchResolver` fails closed rather than launching with no isolation.
  public let claudeConfigDirByWorkspace: [Workspace: String]
  /// Claude's own default config home (`~/.claude`). An account whose home is this folder launches
  /// WITHOUT `CLAUDE_CONFIG_DIR`: setting it, even to this path, makes Claude read a hashed Keychain
  /// entry and `<dir>/.claude.json` instead of the default ones, so a logged-in account reads as
  /// logged out. nil: every account gets `CLAUDE_CONFIG_DIR`.
  public let claudeDefaultConfigDir: String?

  public let codexExecutablePath: String
  public let codexHomeEnvironmentVariable: String
  /// Per-workspace CODEX_HOME override — codex has TWO accounts on this machine, mirroring claude's
  /// personal/work split exactly (command-orc correction 2026-09-08: the account model is uniform
  /// across both providers, Provider x Workspace = 4 subscriptions). A workspace with no entry here is
  /// unsupported — `AgentLaunchResolver` fails closed rather than launching with no isolation.
  public let codexHomeByWorkspace: [Workspace: String]
  /// A Debug run's Codex test home (`--corc-codex-home`, Codex automation plan CX0, A9): then the one Codex
  /// account is the personal one, at this folder (`init` makes `codexHomeByWorkspace` exactly that, whatever map
  /// it is given), and every Codex child that runs for no
  /// account — `codex --version`, `codex --help` — gets it as `CODEX_HOME` too (`codexCheckEnvironment`). nil in
  /// every other run, and always in Release.
  public let codexTestHome: String?
  /// What the readers of a folder's `.codex` layer leave out: with a test home, the real Codex homes; else nothing.
  public let codexLayerSkip: CodexLayerSkip

  public init(
    claudeExecutablePath: String,
    claudeConfigDirEnvironmentVariable: String = "CLAUDE_CONFIG_DIR",
    claudeConfigDirByWorkspace: [Workspace: String],
    claudeDefaultConfigDir: String? = nil,
    codexExecutablePath: String,
    codexHomeEnvironmentVariable: String = "CODEX_HOME",
    codexHomeByWorkspace: [Workspace: String],
    codexTestHome: String? = nil,
    realCodexHomes: [String] = []
  ) {
    self.claudeExecutablePath = claudeExecutablePath
    self.claudeConfigDirEnvironmentVariable = claudeConfigDirEnvironmentVariable
    self.claudeConfigDirByWorkspace = claudeConfigDirByWorkspace
    self.claudeDefaultConfigDir = claudeDefaultConfigDir
    self.codexExecutablePath = codexExecutablePath
    self.codexHomeEnvironmentVariable = codexHomeEnvironmentVariable
    // With a test home it is the one Codex account, whatever map was passed: by construction (A9).
    self.codexHomeByWorkspace = codexTestHome.map { [.personal: $0] } ?? codexHomeByWorkspace
    self.codexTestHome = codexTestHome
    codexLayerSkip = codexTestHome == nil ? .none : CodexLayerSkip(realHomes: realCodexHomes)
  }

  /// The environment of a Codex child that runs for no account (`codex --version`, `codex --help`): `environment`
  /// with `CODEX_HOME` set to `codexTestHome` when there is one; else `environment` as it is, so such a check
  /// sees what it always saw.
  public func codexCheckEnvironment(_ environment: [String: String]) -> [String: String] {
    guard let codexTestHome else { return environment }
    return environment.merging([codexHomeEnvironmentVariable: codexTestHome]) { _, testHome in testHome }
  }

  /// The environment of `provider`'s `--version` check: Codex's through `codexCheckEnvironment`; Claude's as it is.
  public func versionCheckEnvironment(_ provider: Provider, _ environment: [String: String]) -> [String: String] {
    provider == .codex ? codexCheckEnvironment(environment) : environment
  }
}
