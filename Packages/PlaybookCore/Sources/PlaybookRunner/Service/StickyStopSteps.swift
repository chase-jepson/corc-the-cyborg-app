import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// A run's steps with its stop request made sticky (review-pb3 L3): once Stop, the usage stop or quit
/// asked the run to end, every `run.json` it saves while still running names that stop. The pipeline
/// keeps its own copy of the record, so a save after quit's `recordStopRequest` (the rollback's, the
/// findings') would otherwise write the record back without it — and if Corc exits then, the
/// next launch's sweep ends the run `interrupted` (a failure that notifies and counts toward the
/// self-pause) instead of `stopped`. Every other step is the base's.
struct StickyStopSteps: PlaybookRunSteps {
  let base: any PlaybookRunSteps
  let control: PlaybookRunControl

  func saveRun(_ record: PlaybookRunRecord) throws {
    var saved = record
    if saved.isRunning, saved.stopRequest == nil, let stop = control.stopReason { saved.stopRequest = stop }
    try base.saveRun(saved)
  }

  func now() -> Date { base.now() }
  func readState() -> PlaybookStateReading { base.readState() }
  func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws {
    try base.updateState(change)
  }
  func readPlaybook() throws -> PlaybookDefinition { try base.readPlaybook() }
  func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision {
    await base.decide(playbook, states: states)
  }
  func checkCLI(account: Subscription, model: String) async throws -> String {
    try await base.checkCLI(account: account, model: model)
  }
  func makeRun(startedAt: Date) throws -> String { try base.makeRun(startedAt: startedAt) }
  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws {
    try base.saveFile(file, data, runID: runID)
  }
  func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  {
    try await base.createCopy(beforeCreating: beforeCreating)
  }
  func createLeftCopyBehind(_ error: Error) -> Bool { base.createLeftCopyBehind(error) }
  func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws { try await base.lockCopy(copy, owner: owner) }
  func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws { try await base.unlockCopy(copy, owner: owner) }
  func rollBackCopy(_ copy: CreatedWorktree) async throws { try await base.rollBackCopy(copy) }
  func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot { try await base.inspectCopy(copy) }
  func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String] {
    base.missingTargets(targets, in: copy)
  }
  func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot {
    base.snapshotMemory(copy: copy, account: account)
  }
  func readLedger() throws -> FindingsLedger { try base.readLedger() }
  func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt {
    try base.buildPrompt(playbook, commit: commit, ledger: ledger)
  }
  func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval { base.timeLimit(for: playbook) }
  func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult {
    try await base.runAgent(launch, control: control, didStart: didStart, didRecordDescendants: didRecordDescendants)
  }
  func saveLedger(_ ledger: FindingsLedger) throws { try base.saveLedger(ledger) }
}
