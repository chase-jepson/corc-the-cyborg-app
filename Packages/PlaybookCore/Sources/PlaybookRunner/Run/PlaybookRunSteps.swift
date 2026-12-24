import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// What starts one run (plan §3.3).
public struct PlaybookRunRequest: Sendable {
  public let key: PlaybookKey
  /// The project folder the playbook is read from and the copy is made from.
  public let project: URL
  public let trigger: RunTrigger
  /// The slot a scheduled run takes (§3.10); nil for Run Now.
  public let slot: Date?
  /// `PlaybookScheduleClock.dayKey(for: now)`: the day the D8 caps count on.
  public let dayKey: String
  /// The zone `report.md`'s date is written in.
  public let timeZone: TimeZone

  public init(
    key: PlaybookKey, project: URL, trigger: RunTrigger, slot: Date?, dayKey: String, timeZone: TimeZone = .current
  ) {
    self.key = key
    self.project = project
    self.trigger = trigger
    self.slot = slot
    self.dayKey = dayKey
    self.timeZone = timeZone
  }
}

/// How a run ended for its caller.
public enum PlaybookRunReport: Equatable, Sendable {
  /// Nothing was recorded, spent or used up — not even the slot: `state.json` cannot be read (A15),
  /// another run is marked in flight, or the run folder could not be made.
  case notStarted(String)
  /// The run's final record, with its outcome (a skipped slot included).
  case finished(PlaybookRunRecord)
}

/// The steps of one run (plan §3.3), injected so the ORDER is tested with fakes — the `OwnCopyLaunch`
/// pattern. `LivePlaybookRunSteps` passes the real stores, git, and audit CLI. Each step does one
/// thing; `PlaybookRun.run` owns when it happens and what a failure means.
public protocol PlaybookRunSteps: Sendable {
  func now() -> Date

  // MARK: State (§3.1) — every write under the scheduler lock (A7)

  func readState() -> PlaybookStateReading
  /// Reads, changes and writes `state.json` in one step. Throws when it cannot be read or written,
  /// or when `change` throws; nothing is written then.
  func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws

  // MARK: Steps 1–3

  /// Step 1: `PLAYBOOK.md` from the project folder, parsed. Throws for an Invalid or Missing one.
  func readPlaybook() throws -> PlaybookDefinition
  /// Step 2: the account (§3.8) and the spend guard (§3.9).
  func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision
  /// Step 3: the installed CLI's `--version`, refused unless its argv is pinned (C6) and, for Codex,
  /// unless its locked tool list covers `model` (R29), so the refusal comes before the copy. Returns
  /// the version line the command is then built for.
  func checkCLI(account: Subscription, model: String) async throws -> String

  // MARK: The run record

  /// Makes the run's folder; returns its run id.
  func makeRun(startedAt: Date) throws -> String
  func saveRun(_ record: PlaybookRunRecord) throws
  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws

  // MARK: Step 5 and 11: the copy

  /// Makes the copy. Must call `beforeCreating` with the exact copy BEFORE anything is created, and
  /// create nothing when it throws (`WorktreeCreator.create(beforeCreating:)`).
  func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  /// Whether a failed `createCopy` may have left a folder or branch of ours behind.
  func createLeftCopyBehind(_ error: Error) -> Bool
  func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws
  func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws
  /// Removes an untouched copy and its branch; throws when it cannot safely.
  func rollBackCopy(_ copy: CreatedWorktree) async throws

  // MARK: Steps 6 and 10: the fence

  func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot
  /// The playbook's targets that are not in the copy (§3.2: a missing target fails the run).
  func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String]
  /// The audit-only memory stores (A14, C1).
  func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot

  // MARK: Step 7: the prompt

  func readLedger() throws -> FindingsLedger
  /// Reads the reference files from the project folder and builds the prompt (§3.6).
  func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt

  // MARK: Steps 8–9: the agent

  /// The run's time limit (the playbook's, D10).
  func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval
  /// Builds the pinned command — its environment carrying `launch.environmentTag` — and runs it to
  /// its end. `didStart` gets the CLI's pid, group and start time before any output;
  /// `didRecordDescendants` gets each descendant the tree watch records, as it is recorded (PP3).
  /// Throws only when no command may be built (nothing started).
  func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl,
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult

  // MARK: Step 12

  func saveLedger(_ ledger: FindingsLedger) throws
}
