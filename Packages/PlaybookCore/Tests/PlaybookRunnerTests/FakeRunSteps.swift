import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// Fake run steps that log every call, keep state, records and files in memory, and fail the steps
/// named in `failing`. The pipeline's ORDER is read from `log`.
final class FakeRunSteps: PlaybookRunSteps, @unchecked Sendable {
  struct StepFailed: Error, Equatable, CustomStringConvertible {
    let step: String
    var description: String { "\(step) failed" }
  }

  static let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "security")
  static let account = Subscription(provider: .claude, workspace: .personal)
  static let copy = CreatedWorktree(
    path: "/private/tmp/commandos-test/repo.worktrees/playbook-security", branch: "cos/playbook-security",
    baseCommit: "abc123abc123abc123abc123abc123abc123abcd", baseBranch: "main",
    launchDirectory: "/private/tmp/commandos-test/repo.worktrees/playbook-security",
    repositoryToplevel: "/private/tmp/commandos-test/repo")
  static let identity = ProcessStartIdentity(pid: 4242, processGroupID: 4242, startMicroseconds: 1_000_000)
  static let clean = CopySnapshot(
    head: copy.baseCommit, headBranch: copy.branch, branchTip: copy.baseCommit, changes: [], tagsDigest: "tags")
  static let report = """
    Looked at everything.

    ```playbook-findings
    {"version":1,"findings":[{"id":null,"status":"open","severity":"high","title":"Unbounded cache",\
    "location":"App/A.swift:12","detail":"It grows."}]}
    ```
    """

  static func playbook(schedule: PlaybookSchedule = .manual) -> PlaybookDefinition {
    PlaybookDefinition(
      id: key.id, name: "Security", role: "Application security reviewer", targets: ["."], schedule: schedule,
      provider: .claude, account: .auto, model: .auditDefault, timeLimitMinutes: 30, body: "Find the holes.")
  }

  static func agent(
    report: String? = FakeRunSteps.report, exit: Int32 = 0, stop: BoundedProcessStop? = nil,
    violation: ClaudeStreamViolation? = nil, subtype: String = "success", refusedModel: String? = nil
  ) -> AgentRunResult {
    AgentRunResult(
      identity: identity, termination: .exited(exit), stop: stop, violation: violation,
      result: report.map { ClaudeRunResult(subtype: subtype, isError: false, report: $0, deniedTools: ["Bash"], turns: 3) },
      log: Data("{\"type\":\"result\"}\n".utf8), refusedModel: refusedModel)
  }

  private let lock = NSLock()
  private var entries: [String] = []
  let failing: Set<String>
  var stateReading: PlaybookStateReading
  var decision: GuardDecision = .run(account: FakeRunSteps.account, model: "sonnet")
  var agentResult: AgentRunResult = FakeRunSteps.agent()
  var inspections: [CopySnapshot]
  var memory: [MemorySnapshot] = []
  var ledger = FindingsLedger.empty
  private(set) var savedRecords: [PlaybookRunRecord] = []
  private(set) var savedFiles: [PlaybookRunOutputFile: Data] = [:]
  private(set) var savedLedgers: [FindingsLedger] = []
  /// The state when the agent started, and whether `run.json` named the process before it ran on.
  private(set) var stateAtSpawn: PlaybookStates?
  private(set) var isProcessRecordedAtSpawn = false
  /// The records saved before the copy was added (`beforeCreating`).
  private(set) var recordsBeforeAdd: [PlaybookRunRecord] = []
  /// Handed to `didRecordDescendants` in order, after `didStart` and before `duringAgent`.
  var descendantBatches: [[ProcessStartIdentity]] = []
  /// What the run asked `runAgent` to start.
  private(set) var agentLaunch: AgentLaunch?
  /// Called inside `runAgent`, after `didStart`.
  var duringAgent: (PlaybookRunControl) -> Void = { _ in }
  /// Called as the copy is being made (the slot is taken by then).
  var duringCopy: () -> Void = {}
  var createLeavesCopy = false

  init(failing: Set<String> = [], states: PlaybookStates = FakeRunSteps.onState(), inspections: [CopySnapshot]? = nil) {
    self.failing = failing
    stateReading = .readable(states)
    self.inspections = inspections ?? [Self.clean, Self.clean]
  }

  static func onState(watermark: Date = Date(timeIntervalSince1970: 1_000)) -> PlaybookStates {
    PlaybookStates().setting(
      PlaybookRecord.discovered.turningOn(now: watermark, spendHash: "hash"), for: key)
  }

  var log: [String] { lock.withLock { entries } }
  var states: PlaybookStates? { lock.withLock { stateReading.states } }

  private func step(_ name: String) throws {
    lock.withLock { entries.append(name) }
    if failing.contains(name) { throw StepFailed(step: name) }
  }

  private func note(_ name: String) { lock.withLock { entries.append(name) } }

  /// How far the clock moves at each read; 0 keeps it still.
  var secondsPerClockRead: TimeInterval = 0
  private var clockReads = 0

  func now() -> Date {
    let reads = lock.withLock {
      defer { clockReads += 1 }
      return clockReads
    }
    return Date(timeIntervalSince1970: 50_000 + secondsPerClockRead * Double(reads))
  }

  func readState() -> PlaybookStateReading {
    note("readState")
    return lock.withLock { stateReading }
  }

  func updateState(_ change: @escaping @Sendable (PlaybookStates) throws -> PlaybookStates) throws {
    try step("updateState")
    try lock.withLock {
      guard case .readable(let states) = stateReading else { throw StepFailed(step: "unreadable") }
      stateReading = .readable(try change(states))
    }
  }

  func readPlaybook() throws -> PlaybookDefinition {
    try step("readPlaybook")
    return Self.playbook()
  }

  /// Runs after the guard decided, before the slot is taken: a change Chase (or another tick) made
  /// to state.json in between.
  var afterDecide: (PlaybookStates) -> PlaybookStates = { $0 }

  func decide(_ playbook: PlaybookDefinition, states: PlaybookStates) async -> GuardDecision {
    note("decide")
    lock.withLock {
      if case .readable(let current) = stateReading { stateReading = .readable(afterDecide(current)) }
    }
    return decision
  }

  /// Called as the CLI's version is checked, before it can fail.
  var duringCheckCLI: () -> Void = {}

  /// The model each version check was asked about.
  private(set) var checkedModels: [String] = []

  func checkCLI(account: Subscription, model: String) async throws -> String {
    duringCheckCLI()
    lock.withLock { checkedModels.append(model) }
    try step("checkCLI")
    return "2.1.286 (Claude Code)"
  }

  func makeRun(startedAt: Date) throws -> String {
    try step("makeRun")
    return "1970-01-01-135320-ab12"
  }

  func saveRun(_ record: PlaybookRunRecord) throws {
    try step("saveRun")
    lock.withLock {
      savedRecords.append(record)
      if record.copy?.status == .removed { entries.append("saved:copyRemoved") }
      if record.pendingLedgerDigest != nil { entries.append("saved:pendingLedger") }
    }
  }

  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws {
    try step("saveFile(\(file.rawValue))")
    lock.withLock { savedFiles[file] = data }
  }

  func createCopy(beforeCreating: @escaping @Sendable (CreatedWorktree) async throws -> Void) async throws
    -> CreatedWorktree
  {
    try step("prepareCopy")
    duringCopy()
    try await beforeCreating(Self.copy)
    lock.withLock { recordsBeforeAdd = savedRecords }
    try step("worktreeAdd")
    return Self.copy
  }

  func createLeftCopyBehind(_ error: Error) -> Bool { createLeavesCopy }

  func lockCopy(_ copy: CreatedWorktree, owner: UUID) async throws { try step("lockCopy") }
  func unlockCopy(_ copy: CreatedWorktree, owner: UUID) async throws { try step("unlockCopy") }
  func rollBackCopy(_ copy: CreatedWorktree) async throws { try step("rollBackCopy") }

  /// How many `inspectCopy` calls succeed before every later one fails; nil: only `failing` fails it.
  var inspectionsBeforeFailure: Int?
  private var inspectionCount = 0

  func inspectCopy(_ copy: CreatedWorktree) async throws -> CopySnapshot {
    try step("inspectCopy")
    return try lock.withLock {
      defer { inspectionCount += 1 }
      if let limit = inspectionsBeforeFailure, inspectionCount >= limit { throw StepFailed(step: "inspectCopy") }
      return inspections.count > 1 ? inspections.removeFirst() : inspections[0]
    }
  }

  var missing: [String] = []

  func missingTargets(_ targets: [String], in copy: CreatedWorktree) -> [String] {
    note("missingTargets")
    return missing
  }

  func snapshotMemory(copy: CreatedWorktree, account: Subscription) -> MemorySnapshot {
    note("snapshotMemory")
    return lock.withLock { memory.isEmpty ? MemorySnapshot(stores: []) : (memory.count > 1 ? memory.removeFirst() : memory[0]) }
  }

  func readLedger() throws -> FindingsLedger {
    try step("readLedger")
    return ledger
  }

  func buildPrompt(_ playbook: PlaybookDefinition, commit: String, ledger: FindingsLedger) throws -> AuditPrompt {
    try step("buildPrompt")
    return try AuditPrompt.build(playbook: playbook, commit: commit, referenceFiles: [], ledger: ledger)
  }

  func timeLimit(for playbook: PlaybookDefinition) -> TimeInterval { 60 }

  func runAgent(
    _ launch: AgentLaunch, control: PlaybookRunControl, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async throws -> AgentRunResult {
    try step("runAgent")
    lock.withLock {
      stateAtSpawn = stateReading.states
      agentLaunch = launch
    }
    didStart(Self.identity)
    lock.withLock { isProcessRecordedAtSpawn = savedRecords.last?.process == Self.identity }
    for batch in descendantBatches { didRecordDescendants(batch) }
    duringAgent(control)
    note("agentEnded")
    return agentResult
  }

  func saveLedger(_ ledger: FindingsLedger) throws {
    try step("saveLedger")
    lock.withLock { savedLedgers.append(ledger) }
  }

  /// The index of `name` in the log; fails the test when it is not there.
  func index(of name: String, file: StaticString = #filePath, line: UInt = #line) -> Int {
    guard let index = log.firstIndex(of: name) else {
      XCTFail("\(name) never ran: \(log)", file: file, line: line)
      return -1
    }
    return index
  }
}
