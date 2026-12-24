import SessionAllocation
import SessionPaneCore

/// The launch request for a provider's own sign-in command (PP4, the ask's "Sign in"): `claude auth
/// login` or `codex login`, run in a terminal pane for the exact account an agent of that subscription
/// uses. Corc only starts the command: the CLI and the browser handle every credential, and
/// Corc never reads, stores or passes one. Pure — no I/O.
public struct AgentSignInResolver: Sendable {
  private let toolchain: AgentToolchain

  public init(toolchain: AgentToolchain) {
    self.toolchain = toolchain
  }

  /// Fail closed, like `AgentLaunchResolver`: no binary, or an account this Mac does not have, throws.
  /// The environment is an agent's — the same config folder variable, the same host-marker strip — and
  /// no billing variable (`BillingEnvironment`): a key or another endpoint must not steer a sign-in.
  public func request(subscription: Subscription, projectDirectory: String) throws -> SessionLaunchRequest {
    guard !projectDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AgentLaunchError.emptyProjectDirectory
    }
    let removedPrefixes = AgentLaunchResolver.removedEnvironmentPrefixes + BillingEnvironment.names.sorted()

    switch subscription.provider {
    case .claude:
      guard !toolchain.claudeExecutablePath.isEmpty else { throw AgentLaunchError.missingExecutablePath(.claude) }
      guard let configDir = toolchain.claudeConfigDirByWorkspace[subscription.workspace] else {
        throw AgentLaunchError.unsupportedSubscription(subscription)
      }
      // Claude's default folder runs with no CLAUDE_CONFIG_DIR, as its agents do; set, it would sign in
      // to a different Keychain entry than the agents read (`AgentToolchain.claudeDefaultConfigDir`).
      let isDefaultHome =
        toolchain.claudeDefaultConfigDir.map { AgentLaunchResolver.isSameFolder($0, configDir) } ?? false
      let configDirVariable = toolchain.claudeConfigDirEnvironmentVariable
      return SessionLaunchRequest(
        commandName: "claude", configuredExecutablePath: toolchain.claudeExecutablePath,
        arguments: ["auth", "login"], projectDirectory: projectDirectory,
        environmentOverrides: isDefaultHome ? [:] : [configDirVariable: configDir],
        removedEnvironmentPrefixes: removedPrefixes + (isDefaultHome ? [configDirVariable] : []))

    case .codex:
      guard !toolchain.codexExecutablePath.isEmpty else { throw AgentLaunchError.missingExecutablePath(.codex) }
      guard let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace] else {
        throw AgentLaunchError.unsupportedSubscription(subscription)
      }
      return SessionLaunchRequest(
        commandName: "codex", configuredExecutablePath: toolchain.codexExecutablePath,
        arguments: ["login"], projectDirectory: projectDirectory,
        environmentOverrides: [toolchain.codexHomeEnvironmentVariable: codexHome],
        removedEnvironmentPrefixes: removedPrefixes)
    }
  }

  /// The sign-in pane's header label, e.g. "sign in · claude·personal" — never an agent's label.
  public static func label(for subscription: Subscription) -> String {
    "sign in · \(subscription.provider.rawValue)·\(subscription.workspace.rawValue)"
  }
}
