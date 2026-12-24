import Foundation
import OrchestrationCore
import SessionAllocation
import WorktreeCore

/// One audit CLI's provider-specific parts (provider parity PP8). The run pipeline (`PlaybookRun`,
/// `LivePlaybookRunSteps`) is the same for every provider; what differs lives here:
///
/// - the command: the version pin, the pinned argv and the stripped environment (this protocol);
/// - the memory check: the stores only this provider's audit could write (`AuditMemoryCheck`);
/// - and, carried by the command's `AuditAttestation` so `AuditAgentRun` needs nothing else, the
///   stream watcher with its report text, and the process rules.
///
/// Gated by structure (review LOW-4): the only code that hands out an adapter is
/// `AuditCommandBuilder.adapter(for:)`, which refuses Codex while `PlaybookTunables.isCodexAllowed`
/// is false, and `CodexAuditAdapter` cannot be made without the `AuditGatePass` only that file can
/// make. Nothing ungated can build or version-check a command.
protocol AuditProviderAdapter: Sendable {
  var provider: Provider { get }

  /// Step 3: the environment `<cli> --version` runs with — the audit environment with no run tag,
  /// working in `folder` (never a project).
  func versionEnvironment(
    base: [String: String], account: AgentAccount, defaultClaudeConfigHome: String?, folder: URL
  ) throws(AuditCommandError) -> [String: String]

  /// Step 3: refuses a version whose argv this adapter has not proved, and a version or `model` the
  /// command could not be built for (Codex: its locked tool list), before the run makes its copy.
  func checkPinned(_ reportedVersion: String, model: String) throws(AuditCommandError)

  /// Step 8: the one command a run may start.
  func command(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?
  ) throws(AuditCommandError) -> AuditCommand
}

/// Steps 7 and 10: what is in the stores only one provider's audit could write. Reading them starts
/// nothing, so it needs no gate — and it can do nothing else.
protocol AuditMemoryCheck: Sendable {
  func memorySnapshot(configHome: String, copy: CreatedWorktree) -> MemorySnapshot
}

/// The memory check for each provider, with no gate. It is not an adapter: it cannot build or
/// version-check a command.
enum AuditMemoryChecks {
  static func check(for provider: Provider) -> any AuditMemoryCheck {
    switch provider {
    case .claude: ClaudeMemoryCheck()
    case .codex: CodexMemoryCheck()
    }
  }
}
