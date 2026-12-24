import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PP3 #2–#3 (O5, A4): the run's tag and descendants in `run.json`, saved as they appear.
final class RunProcessTreeTests: XCTestCase {
  private let tag = "0E5D4C3B-2A19-4807-B6F5-E4D3C2B1A090"

  private func identity(_ pid: Int32, start: UInt64 = 1_000) -> ProcessStartIdentity {
    ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: start)
  }

  // MARK: - The record

  func testEachProcessIsRecordedOnceInTheOrderSeen() {
    let tree = RunProcessTree(environmentTag: tag)
      .recording([identity(10), identity(11)])
      .recording([identity(11), identity(12), identity(10)])
    XCTAssertEqual(tree.descendants.map(\.pid), [10, 11, 12])
    XCTAssertEqual(tree.unrecordedDescendants, 0)
  }

  /// A pid seen again with another start time is another process: it is recorded too.
  func testAReusedPidIsAnotherProcess() {
    let tree = RunProcessTree(environmentTag: tag).recording([identity(10, start: 1)]).recording([identity(10, start: 2)])
    XCTAssertEqual(tree.descendants.map(\.startMicroseconds), [1, 2])
  }

  /// ⟲ At the limit, recorded processes that are gone make room first; what still does not fit is
  /// counted, so a reader knows the record is not the whole tree.
  func testAtTheLimitGoneOnesMakeRoomAndTheRestIsCounted() {
    let full = RunProcessTree(environmentTag: tag).recording(
      (1...Int32(RunProcessTree.descendantLimit)).map { identity($0) }, isPresent: { _ in true })
    XCTAssertEqual(full.descendants.count, RunProcessTree.descendantLimit)

    let roomy = full.recording([identity(9_001), identity(9_002)], isPresent: { $0.pid > 1 })
    XCTAssertEqual(roomy.descendants.count, RunProcessTree.descendantLimit)
    XCTAssertEqual(roomy.descendants.last?.pid, 9_001)
    XCTAssertEqual(roomy.unrecordedDescendants, 1)
    XCTAssertFalse(roomy.descendants.contains { $0.pid == 1 }, "the gone one was kept")
  }

  /// ⟲ The sweep looks for the tag only when it is a UUID: a damaged `run.json` sends it after
  /// nothing.
  func testOnlyAUUIDTagIsLookedFor() {
    XCTAssertEqual(RunProcessTree(environmentTag: tag).environmentEntry, "COMMANDOS_AUDIT_RUN=\(tag)")
    XCTAssertNil(RunProcessTree(environmentTag: "").environmentEntry)
    XCTAssertNil(RunProcessTree(environmentTag: "\(tag)\nPATH=/usr/bin").environmentEntry)
  }

  /// A record written before PP3 has no process tree and still reads; a new one reads back whole.
  func testOldAndNewRecordsRead() throws {
    var record = PlaybookRunRecord(
      runID: "2026-10-01-120000-ab12", playbook: FakeRunSteps.key, projectFolder: "/private/tmp/commandos-test/repo",
      trigger: .runNow, slot: nil, startedAt: Date(timeIntervalSince1970: 1_000))
    let old = try PlaybookJSON.encoder().encode(record)
    XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("processTree"))
    XCTAssertNil(try PlaybookJSON.decoder().decode(PlaybookRunRecord.self, from: old).processTree)

    record.processTree = RunProcessTree(environmentTag: tag).recording([identity(42)])
    let new = try PlaybookJSON.encoder().encode(record)
    XCTAssertEqual(try PlaybookJSON.decoder().decode(PlaybookRunRecord.self, from: new), record)
  }

  // MARK: - The run saves them

  private func run(_ steps: some PlaybookRunSteps, control: PlaybookRunControl = PlaybookRunControl()) async
    -> PlaybookRunRecord?
  {
    let request = PlaybookRunRequest(
      key: FakeRunSteps.key, project: URL(fileURLWithPath: FakeRunSteps.key.repository), trigger: .runNow, slot: nil,
      dayKey: "1970-01-01")
    guard case .finished(let record) = await PlaybookRun.run(request, steps: steps, control: control) else { return nil }
    return record
  }

  /// ⟲ PP3 #3: the CLI is launched with a fresh tag, and `run.json` names that tag from the save at
  /// its start — while the CLI is still suspended, before it runs anything.
  func testTheTagIsOnRecordWhenTheCLIStartsAndItIsTheLaunchesTag() async throws {
    let steps = FakeRunSteps()
    _ = await run(steps)
    let launched = try XCTUnwrap(steps.agentLaunch?.environmentTag)
    XCTAssertNotNil(UUID(uuidString: launched))
    let atStart = try XCTUnwrap(steps.savedRecords.first { $0.process == FakeRunSteps.identity })
    XCTAssertEqual(atStart.processTree?.environmentTag, launched)

    let other = FakeRunSteps()
    _ = await run(other)
    XCTAssertNotEqual(other.agentLaunch?.environmentTag, launched, "two runs share a tag")
  }

  /// ⟲ PP3 #2: each batch the tree watch reports is saved at once, on top of what is on record, and
  /// the final record keeps them.
  func testEachDescendantBatchIsSavedAsItAppears() async throws {
    let steps = FakeRunSteps()
    steps.descendantBatches = [[identity(501)], [identity(502), identity(501)]]
    let final = await run(steps)
    let running = steps.savedRecords.filter { $0.isRunning && $0.process == FakeRunSteps.identity }
    XCTAssertEqual(
      Array(running.map { $0.processTree?.descendants.map(\.pid) ?? [] }.prefix(3)), [[], [501], [501, 502]])
    XCTAssertEqual(final?.processTree?.descendants.map(\.pid), [501, 502])
    XCTAssertEqual(final?.processTree?.environmentTag, steps.agentLaunch?.environmentTag)
  }

  /// ⟲ A descendant that can't be put on record could outlive a crash unseen (as A5 says of the CLI):
  /// the run kills its CLI at once and fails, saying why.
  func testADescendantThatCannotBeRecordedStopsTheRun() async throws {
    let base = FakeRunSteps()
    base.descendantBatches = [[identity(601)]]
    let control = PlaybookRunControl()
    let final = await run(DescendantSaveFailingSteps(base: base), control: control)
    XCTAssertTrue(control.wasKilledForRun)
    XCTAssertEqual(
      final?.outcome?.result, .failed(reason: "A process the audit CLI started could not be recorded, so the run was stopped."))
  }
}

/// `FakeRunSteps` whose `run.json` saves fail once the record names a descendant, while the run is
/// still running.
private struct DescendantSaveFailingSteps: PlaybookRunSteps {
  let base: FakeRunSteps

  func saveRun(_ record: PlaybookRunRecord) throws {
    if record.isRunning, record.processTree?.descendants.isEmpty == false {
      throw FakeRunSteps.StepFailed(step: "saveRun(descendants)")
    }
    try base.saveRun(record)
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
  { try await base.createCopy(beforeCreating: beforeCreating) }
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
