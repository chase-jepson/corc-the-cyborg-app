import SessionAllocation

/// One account this Mac can run: its subscription, its provider's binary, and its config home (the
/// `CLAUDE_CONFIG_DIR` / `CODEX_HOME` folder). Pure data from `AgentToolchain`.
public struct AgentAccount: Sendable, Equatable {
  public let subscription: Subscription
  public let executablePath: String
  public let configHome: String

  public init(subscription: Subscription, executablePath: String, configHome: String) {
    self.subscription = subscription
    self.executablePath = executablePath
    self.configHome = configHome
  }
}

extension AgentToolchain {
  /// Every account this Mac has, provider by provider in `Workspace.allCases` order — exactly the
  /// accounts the launch pickers offer (`workspaces(for:)`). The usage view probes these and no others.
  public var accounts: [AgentAccount] {
    Provider.allCases.flatMap { provider in
      workspaces(for: provider).compactMap { workspace in
        let isClaude = provider == .claude
        let homes = isClaude ? claudeConfigDirByWorkspace : codexHomeByWorkspace
        guard let home = homes[workspace] else { return nil }
        return AgentAccount(
          subscription: Subscription(provider: provider, workspace: workspace),
          executablePath: isClaude ? claudeExecutablePath : codexExecutablePath,
          configHome: home)
      }
    }
  }
}
