import AgentBridgeCore
import Foundation

/// The answers one launch reads from the user's own config files, each kept by a `LaunchLookupCache`
/// (review-f2 B9, N1), and what the launch does without one — always the safe side:
/// - MED-4: whether the user's Claude setup defines an MCP server named `commandos`. Unknown
///   (`UserServerCheck.unchecked`) fails closed like a found one: the launch passes no `permissions.allow`
///   entries, and Corc says which of the two it was (review-f6 B5).
/// - The user's Claude status line. Unknown on the main thread: Corc's status line with nothing
///   chained; a bounded read that ran out of time: none of ours (`Lookup.withoutAnswer`).
/// - B11: whether the user's Codex config defines `mcp_servers.commandos`. Found or unknown: the launch
///   gets no `commandos` server at all (Codex would merge ours into the user's table).
/// - V1h delta 4: whether the user's Claude settings turn hooks off (`ClaudeHooksCheck`). Unknown: the
///   pane says nothing of it (the launch is the same either way).
///
/// "Unknown" is no answer yet, an answer older than `LaunchLookupFreshness.maximumAge`, or a read that ran
/// out of time. `waitingUpTo` is nil on the main thread, which never waits on a file.
public final class AgentLaunchLookups: Sendable {
  private let claudeServers: LaunchLookupCache<UserServerCheck>
  private let claudeStatusLines: LaunchLookupCache<ClaudeStatusLineResolver.Lookup>
  private let claudeHooks: LaunchLookupCache<ClaudeHooksCheck>
  /// Keyed by the account's `CODEX_HOME` and the launch folder.
  private let codexServers: LaunchLookupCache<UserServerCheck>

  /// `clock` and `startThread` as `LaunchLookupCache` takes them (tests pass their own).
  public init(
    claudeServer: @escaping @Sendable (LaunchLookupKey) -> UserServerCheck,
    claudeStatusLine: @escaping @Sendable (LaunchLookupKey) -> ClaudeStatusLineResolver.Lookup,
    codexServer: @escaping @Sendable (LaunchLookupKey) -> UserServerCheck,
    claudeHooks: @escaping @Sendable (LaunchLookupKey) -> ClaudeHooksCheck = { _ in .unknown },
    clock: @escaping @Sendable () -> TimeInterval = LaunchLookupFreshness.now,
    startThread: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { Thread.detachNewThread($0) }
  ) {
    claudeServers = LaunchLookupCache(clock: clock, read: claudeServer, startThread: startThread)
    claudeStatusLines = LaunchLookupCache(clock: clock, read: claudeStatusLine, startThread: startThread)
    self.claudeHooks = LaunchLookupCache(clock: clock, read: claudeHooks, startThread: startThread)
    codexServers = LaunchLookupCache(clock: clock, read: codexServer, startThread: startThread)
  }

  /// The lookups over the user's real files, read-only. `defaultClaudeAccount`: `~/.claude`, whose
  /// `.claude.json` sits beside it. `codexLayerSkip`: what a Debug test-home run's Codex layers leave out.
  public static func reading(
    helperPath: String, defaultClaudeAccount: String?, codexLayerSkip: CodexLayerSkip = .none
  ) -> AgentLaunchLookups {
    AgentLaunchLookups(
      claudeServer: { key in
        UserServerCheck(
          ClaudeMCPServerCheck.check(
            serverName: BridgeTool.serverName, launchDirectory: key.launchDirectory,
            accountConfigDirectory: key.accountConfigDirectory,
            isDefaultAccount: key.accountConfigDirectory == defaultClaudeAccount, read: ClaudeMCPServerCheck.readFile))
      },
      claudeStatusLine: { key in
        let statusLine = ClaudeStatusLineResolver.resolve(
          launchDirectory: key.launchDirectory, accountConfigDirectory: key.accountConfigDirectory,
          helperPath: helperPath, read: ClaudeStatusLineResolver.readSettingsFile)
        return statusLine.map(ClaudeStatusLineResolver.Lookup.found) ?? .none
      },
      codexServer: { key in
        UserServerCheck(
          CodexMCPServerCheck.check(
            serverName: BridgeTool.serverName, codexHome: key.accountConfigDirectory,
            launchDirectory: key.launchDirectory, read: CodexMCPServerCheck.readFile,
            hasManagedPreferences: CodexMCPServerCheck.hasManagedPreferences, layerSkip: codexLayerSkip))
      },
      claudeHooks: { key in
        ClaudeHooksCheck.check(
          launchDirectory: key.launchDirectory, accountConfigDirectory: key.accountConfigDirectory,
          read: ClaudeStatusLineResolver.readSettingsFile)
      })
  }

  /// MED-4 for a Claude launch of `account` in `launchDirectory`; no answer that counts is `unchecked`.
  public func claudeServer(
    account: String, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> UserServerCheck {
    claudeServers.answer(Self.key(account, launchDirectory), waitingUpTo: wait) ?? .unchecked
  }

  /// The user's effective status line for a Claude launch, read-only (§3.3 #2, LOW-2).
  public func claudeStatusLine(
    account: String, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> ClaudeStatusLineResolver.Lookup {
    claudeStatusLines.answer(Self.key(account, launchDirectory), waitingUpTo: wait)
      ?? .withoutAnswer(couldWait: wait != nil)
  }

  /// Whether the user's Claude settings turn hooks off for a launch of `account` in `launchDirectory`
  /// (V1h delta 4); no answer that counts is `unknown`.
  public func claudeHooks(account: String, launchDirectory: String, waitingUpTo wait: TimeInterval?) -> ClaudeHooksCheck {
    claudeHooks.answer(Self.key(account, launchDirectory), waitingUpTo: wait) ?? .unknown
  }

  /// B11 for a Codex launch of the account at `codexHome` in `launchDirectory`; no answer that counts is
  /// `unchecked`.
  public func codexServer(
    codexHome: String, launchDirectory: String, waitingUpTo wait: TimeInterval?
  ) -> UserServerCheck {
    codexServers.answer(Self.key(codexHome, launchDirectory), waitingUpTo: wait) ?? .unchecked
  }

  /// Reads every answer ahead for these accounts and launch folders, in the background.
  public func warm(claudeAccounts: [String], codexHomes: [String] = [], launchDirectories: [String]) {
    for directory in launchDirectories {
      for account in Set(claudeAccounts) {
        claudeServers.warm(Self.key(account, directory))
        claudeStatusLines.warm(Self.key(account, directory))
        claudeHooks.warm(Self.key(account, directory))
      }
      for codexHome in Set(codexHomes) {
        codexServers.warm(Self.key(codexHome, directory))
      }
    }
  }

  private static func key(_ account: String, _ launchDirectory: String) -> LaunchLookupKey {
    LaunchLookupKey(accountConfigDirectory: account, launchDirectory: launchDirectory)
  }
}

/// How long one launch may wait for a launch lookup that has no answer yet (review-f2 B9). Every launch runs off
/// the main thread now (K1c), so its kind decides, never its thread (review-kickoff LOW-3).
public enum LaunchLookupWait: Sendable, Equatable {
  /// A New Session's — the rule it had on the main thread (corc4's B9): nothing is waited for. A status line not read
  /// yet installs Corc's with nothing chained; an unchecked server fails closed; an unknown hooks setting says
  /// nothing.
  case never
  /// A relaunch's, an Own copy's, a successor's and its kickoff's question: up to `ClaudeStatusLineResolver.lookupTimeout`
  /// for a fresh answer; a status line still unread then is unknown, and the launch gets none of ours.
  case briefly

  /// `AgentLaunchLookups`' `waitingUpTo`.
  public var seconds: TimeInterval? {
    switch self {
    case .never: nil
    case .briefly: ClaudeStatusLineResolver.lookupTimeout
    }
  }
}
