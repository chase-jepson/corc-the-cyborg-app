import Foundation
import OrchestrationCore
import SessionAllocation
import WorktreeCore

/// Codex's audit parts (PP8): the exact-pinned 0.157.1 argv with PP0's read fence, its event watch
/// and report (`CodexEventExpectation`). Its memory check is `CodexMemoryCheck`. It can be made only
/// with an `AuditGatePass`, which only `AuditCommandBuilder`'s gate makes: while
/// `PlaybookTunables.isCodexAllowed` is false, no code in the module can get one. It keeps the pass,
/// so an initializer in an extension elsewhere cannot skip it (review R1).
struct CodexAuditAdapter: AuditProviderAdapter {
  private let pass: AuditGatePass

  init(_ pass: AuditGatePass) {
    self.pass = pass
  }

  var provider: Provider { .codex }

  func versionEnvironment(
    base: [String: String], account: AgentAccount, defaultClaudeConfigHome: String?, folder: URL
  ) throws(AuditCommandError) -> [String: String] {
    try AuditEnvironment.codex(base: base, codexHome: account.configHome, launchDirectory: folder)
  }

  func checkPinned(_ reportedVersion: String, model: String) throws(AuditCommandError) {
    try CodexAuditCommand.checkPinned(reportedVersion, model: model)
  }

  func command(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?
  ) throws(AuditCommandError) -> AuditCommand {
    try CodexAuditCommand.make(request, directoryExists: directoryExists, realPath: realPath)
  }
}

/// Codex's memory check: its thread store (`CodexThreadStore`).
struct CodexMemoryCheck: AuditMemoryCheck {
  func memorySnapshot(configHome: String, copy: CreatedWorktree) -> MemorySnapshot {
    let folders = CodexThreadStore.folders(of: copy)
    return MemorySnapshot(stores: [CodexThreadStore.snapshot(codexHome: configHome, folders: folders)])
  }
}
