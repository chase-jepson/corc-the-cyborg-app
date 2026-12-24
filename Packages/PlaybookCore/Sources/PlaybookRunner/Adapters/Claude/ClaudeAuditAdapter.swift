import Foundation
import OrchestrationCore
import SessionAllocation
import WorktreeCore

/// Claude's audit parts (PP8 #1): the code PB2a–PP3 proved, moved behind `AuditProviderAdapter`
/// with no change in behavior. Its process rules are none: Claude's init attests the working folder,
/// and its children stay in its process group (PB0 A5).
struct ClaudeAuditAdapter: AuditProviderAdapter {
  var provider: Provider { .claude }

  func versionEnvironment(
    base: [String: String], account: AgentAccount, defaultClaudeConfigHome: String?, folder: URL
  ) throws(AuditCommandError) -> [String: String] {
    try AuditEnvironment.claude(
      base: base, configHome: account.configHome, defaultConfigHome: defaultClaudeConfigHome, launchDirectory: folder)
  }

  /// Claude's model is checked by its init attestation (O3), not here.
  func checkPinned(_ reportedVersion: String, model: String) throws(AuditCommandError) {
    try ClaudeAuditCommand.checkPinned(reportedVersion)
  }

  func command(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?
  ) throws(AuditCommandError) -> AuditCommand {
    try ClaudeAuditCommand.make(request, directoryExists: directoryExists, realPath: realPath)
  }
}

/// Claude's memory check: its folders keyed to the copy's path (`AuditMemoryStores`).
struct ClaudeMemoryCheck: AuditMemoryCheck {
  func memorySnapshot(configHome: String, copy: CreatedWorktree) -> MemorySnapshot {
    AuditMemoryStores.snapshot(AuditMemoryStores.auditOnlyStores(configHome: configHome, copy: copy))
  }
}
