import AgentSignalsCore
import Foundation
import SessionAllocation

/// Which automation parts have their consumer in this build (corc4's ruling on review-i1a MED-4). A part
/// whose consumer is missing would only leave work that nothing reads — a hook spool nothing rolls, a
/// status-line chain nothing reads, MCP tools nothing serves — so it stays off. Not a setting: the lane
/// that lands a consumer flips its one line below and updates its test (`AutomationLaunchPartsTests`).
public struct AutomationConsumers: Sendable, Equatable {
  /// I1b's signals reader, which tails and rolls `signals.jsonl`: the consumer of the hooks and of the
  /// status-line chain.
  public var hasSignalsReader: Bool
  /// F2's bridge, which serves the `commandos` MCP tools: the consumer of the MCP server and of its
  /// `permissions.allow` entries.
  public var hasBridge: Bool

  public init(hasSignalsReader: Bool, hasBridge: Bool) {
    self.hasSignalsReader = hasSignalsReader
    self.hasBridge = hasBridge
  }

  /// What this build has.
  public static let inThisBuild = AutomationConsumers(hasSignalsReader: signalsReaderLanded, hasBridge: bridgeLanded)

  /// I1b's signals reader and its spool roll are in (`AgentSignalsService`, `AgentPaneMonitors`).
  static let signalsReaderLanded = true

  /// F2's bridge serves the tools (`MessagingService` over `MessagingBridgeHandler`).
  static let bridgeLanded = true
}

/// What an agent's lineage lets its launch do (A23, review-i1a MED-6).
public enum AgentLineageUse: Sendable, Equatable {
  /// A lineage that loaded, or a new agent's empty one.
  case usable
  /// A journal that can't be used: the agent is kept, with reads only — no MCP server, no
  /// `permissions.allow` entries, no writes — and the reason is what its pane says.
  case readsOnly(String)

  public var allowsWrites: Bool { self == .usable }
}

extension AutomationLaunchArguments.Parts {
  /// The parts one launch gets — the one place they are decided (review-i1a MED-3); the App only
  /// gathers the facts:
  /// - the hooks and the status-line chain only for Claude, and only once their consumer is in the build
  ///   (`AutomationConsumers`); the status line also only with Settings ▸ "Use Claude's status line"; the team's
  ///   hooks only on a CLI version (`cliVersion`, the `--version` line the write gate reads: the only version known
  ///   before the session runs) at or past the lowest proven to take them (`SignalSupport.teamHookMinimumVersion`) —
  ///   an unknown version gets none;
  /// - writes (the kickoff, the MCP server) only where the write gate allows them (`writeGate`, A17: every Claude
  ///   version Corc can read; Codex needs Codex writes on, A20) and a usable
  ///   lineage (`lineage`, A23);
  /// - the MCP server and its `permissions.allow` entries also only with Settings ▸ Messages and the
  ///   bridge in the build;
  /// - the allow entries never when the user's own setup may already name an MCP server `commandos`
  ///   (`userMayDefineServer`, fail closed: MED-4; no default, so every caller says: review-cx LOW-c) —
  ///   our exact names would pre-approve that server's tools; for Codex, then no server at all
  ///   (review-f2 B11): Codex merges our `-c` keys into the user's table of that name, mixing the
  ///   user's `env` and the rest into our server;
  /// - Codex's notice hides only after their no-spend parse check passed on this binary.
  public static func forLaunch(
    provider: Provider, usesClaudeStatusLine: Bool, messagesEnabled: Bool, writeGate: WriteGate, cliVersion: String?,
    codexNoticesParse: Bool, lineage: AgentLineageUse, userMayDefineServer: Bool,
    consumers: AutomationConsumers = .inThisBuild
  ) -> Self {
    let isClaude = provider == .claude
    let keepsServer = isClaude || !userMayDefineServer
    let hooks = isClaude && consumers.hasSignalsReader
    return Self(
      hooks: hooks, teamHooks: hooks && SignalSupport.takesTeamHooks(cliVersion),
      statusLine: isClaude && usesClaudeStatusLine && consumers.hasSignalsReader,
      messages: messagesEnabled && consumers.hasBridge && keepsServer,
      writes: writeGate.isAllowed && lineage.allowsWrites,
      codexNotices: !isClaude && codexNoticesParse,
      preApprovesTools: !userMayDefineServer)
  }
}
