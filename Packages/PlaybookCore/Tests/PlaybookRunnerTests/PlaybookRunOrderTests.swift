import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PB2b issue 1 (plan §3.3, A5, O10): the run's order with fake steps.
final class PlaybookRunOrderTests: XCTestCase {
  private let key = FakeRunSteps.key
  private let slot = Date(timeIntervalSince1970: 40_000)

  private func request(_ trigger: RunTrigger = .scheduled) -> PlaybookRunRequest {
    PlaybookRunRequest(
      key: key, project: URL(fileURLWithPath: key.repository), trigger: trigger,
      slot: trigger == .scheduled ? slot : nil, dayKey: "1970-01-01", timeZone: TimeZone(identifier: "UTC")!)
  }

  private struct NotFinished: Error {}

  private func run(_ steps: FakeRunSteps, _ trigger: RunTrigger = .scheduled, control: PlaybookRunControl = .init())
    async throws -> PlaybookRunRecord
  {
    guard case .finished(let record) = await PlaybookRun.run(request(trigger), steps: steps, control: control) else {
      XCTFail("the run did not finish")
      throw NotFinished()
    }
    return record
  }

  private func dirty(_ change: String = "? notes.txt") -> CopySnapshot {
    CopySnapshot(
      head: FakeRunSteps.copy.baseCommit, headBranch: FakeRunSteps.copy.branch, branchTip: FakeRunSteps.copy.baseCommit,
      changes: [change], tagsDigest: "tags")
  }

  // MARK: The order

  /// ⟲ The slot is taken in state.json before the agent spends anything: at spawn, the state already
  /// marks the run and its watermark is the slot.
  func testTakesTheSlotBeforeTheAgentStarts() async throws {
    let steps = FakeRunSteps()
    let record = try await run(steps)

    let atSpawn = try XCTUnwrap(steps.stateAtSpawn?.record(for: key))
    XCTAssertEqual(atSpawn.runningRunID, record.runID)
    XCTAssertEqual(atSpawn.watermark, slot)
    XCTAssertEqual(atSpawn.scheduledRunsOnDay, 1)
    XCTAssertLessThan(steps.index(of: "updateState"), steps.index(of: "prepareCopy"))
  }

  /// ⟲ A5: run.json names the CLI's pid, group and start time the moment it starts.
  func testSavesTheProcessIdentityAtSpawn() async throws {
    let steps = FakeRunSteps()
    let record = try await run(steps)

    XCTAssertTrue(steps.isProcessRecordedAtSpawn)
    XCTAssertEqual(record.process, FakeRunSteps.identity)
  }

  /// ⟲ O10: the copy is in run.json (path, branch, owner UUID) before `git worktree add`, then
  /// locked under that same UUID, and held locked while the agent runs.
  func testRecordsTheCopyBeforeItIsMadeThenLocksItForTheRun() async throws {
    let steps = FakeRunSteps()
    let record = try await run(steps)

    let recorded = try XCTUnwrap(steps.recordsBeforeAdd.last?.copy)
    XCTAssertEqual(recorded.worktree, FakeRunSteps.copy)
    XCTAssertEqual(recorded.status, .making)
    XCTAssertEqual(record.copy?.ownerID, recorded.ownerID)
    let order = ["prepareCopy", "worktreeAdd", "lockCopy", "runAgent", "agentEnded", "unlockCopy", "rollBackCopy"]
    let indices = order.map { steps.index(of: $0) }
    XCTAssertEqual(indices, indices.sorted(), "\(steps.log)")
  }

  /// ⟲ A clean run unlocks and removes its copy, saves findings and the ledger, then marks the
  /// outcome in run.json and state.json.
  func testCleanRunRemovesTheCopyAndRecordsItsFindings() async throws {
    let steps = FakeRunSteps()
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.completed(FindingsCounts(
      new: 1, reopened: 0, stillOpen: 0, resolved: 0, notRechecked: 0, notSent: 0))))
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(steps.savedLedgers.last?.findings.map(\.id), ["F-1"])
    XCTAssertNotNil(steps.savedFiles[.findings])
    XCTAssertEqual(record.permissionDenials, ["Bash"])
    XCTAssertTrue(record.isUnread, "a new finding is news (D2)")
    XCTAssertNil(steps.states?.record(for: key)?.runningRunID)
    XCTAssertEqual(steps.states?.record(for: key)?.mode, .on)
    let report = String(decoding: try XCTUnwrap(steps.savedFiles[.report]), as: UTF8.self)
    XCTAssertTrue(report.contains("1 new · 0 reopened"), report)
    XCTAssertTrue(report.contains("Looked at everything."), report)
  }

  /// ⟲ QA4 LOW-5(b): the run line said 37 s and report.md 38 s. The report's duration is now the one
  /// the window shows for the saved run: the same end time and the same rounding.
  func testTheReportsDurationIsTheOneTheWindowShows() async throws {
    let steps = FakeRunSteps()
    steps.secondsPerClockRead = 18.8
    let record = try await run(steps, .runNow)

    let report = String(decoding: try XCTUnwrap(steps.savedFiles[.report]), as: UTF8.self)
    let shown = PlaybookTimeText.duration(try XCTUnwrap(record.endedAt).timeIntervalSince(record.startedAt))
    XCTAssertTrue(report.contains("- Duration: \(shown)\n"), "the window says \(shown); the report:\n\(report)")
  }

  /// ⟲ QA4 LOW-5(b): one rounding rule — the window's — for any length.
  func testTheReportRoundsDurationsAsTheWindowDoes() {
    let started = Date(timeIntervalSince1970: 0)
    for seconds in [0, 37.6, 59.5, 270.4, 3_900] {
      let record = PlaybookRunRecord(
        runID: "1970-01-01-000000-ab12", playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil,
        startedAt: started
      ).finished(PlaybookRunOutcome(.stopped), at: started.addingTimeInterval(seconds), pausedItself: false)
      let report = RunReportText.make(record: record, agentReport: nil, timeZone: TimeZone(identifier: "UTC")!)
      XCTAssertTrue(
        report.contains("- Duration: \(PlaybookTimeText.duration(seconds))\n"), "\(seconds) s: \(report)")
    }
  }

  /// The watcher's kill for an init that breaks the attestation (a model Claude does not know is no
  /// breach since R18: `PlaybookModelNotFoundRunTests`).
  private let initMismatch = FakeRunSteps.agent(
    report: nil, violation: .initMismatch([.permissionMode("bypassPermissions")]))

  /// ⟲ QA4 MED-1: an init mismatch is a breach that pauses (plan §3.3 step 8), yet its copy stayed
  /// clean and was removed. The notice says what the record holds, never "files changed … kept".
  func testAnInitMismatchBreachSaysItsCleanCopyWasRemoved() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = initMismatch
    let record = try await run(steps)

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertEqual(record.fenceProblems, [])
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertTrue(record.pausedItself)
    XCTAssertEqual(
      PlaybookNotice.make(for: record)?.body,
      "Failed: The CLI started with permission mode bypassPermissions. Fence breach: Corc "
        + "stopped the CLI. The run's copy was unchanged, so Corc removed it. The playbook paused itself: "
        + "resume it in Playbooks.")
  }

  /// ⟲ QA4 MED-1: the same kill with a dirty copy: the fence check did not pass and the copy is kept.
  func testAnInitMismatchWithADirtyCopySaysTheCopyWasKept() async throws {
    let steps = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty()])
    steps.agentResult = initMismatch
    let record = try await run(steps)

    XCTAssertEqual(record.copy?.keptReason?.hasPrefix("Fence breach"), true)
    XCTAssertEqual(
      PlaybookNotice.make(for: record)?.body,
      "Failed: The CLI started with permission mode bypassPermissions. Fence breach: the fence "
        + "check did not pass, so Corc kept the run's copy for you to check. The playbook paused itself: "
        + "resume it in Playbooks.")
  }

  /// The facts a breach's text reads from the record: a kept copy only while it is kept.
  func testFenceFactsFollowTheCopysStatus() throws {
    let base = PlaybookRunRecord(
      runID: "1970-01-01-135320-ab12", playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 0))
    let copy = PlaybookRunCopy(ownerID: UUID(), worktree: FakeRunSteps.copy, status: .making)
    let statuses: [(PlaybookCopyStatus?, PlaybookFenceFacts.Copy)] = [
      (nil, .notOnRecord), (.making, .notOnRecord), (.inUse, .notOnRecord), (.removed, .removed),
      (.kept(reason: "x"), .kept), (.removedLater, .removedLater),
    ]
    for (status, expected) in statuses {
      let record = status.map { base.withCopy(copy).withCopyStatus($0) } ?? base
      XCTAssertEqual(record.fenceFacts, PlaybookFenceFacts(hasFenceProblems: false, copy: expected), "\(String(describing: status))")
    }
    var dirty = base
    dirty.fenceProblems = ["Files in the copy changed: ? notes.txt."]
    XCTAssertTrue(dirty.fenceFacts.hasFenceProblems)
  }

  /// ⟲ A dirty copy after the run: kept (never rolled back), a fence breach, the playbook paused,
  /// and the ledger left alone even though the agent sent findings.
  func testDirtyCopyIsKeptAsAFenceBreachAndPauses() async throws {
    let steps = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty()])
    let record = try await run(steps)

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertFalse(steps.log.contains("rollBackCopy"))
    XCTAssertTrue(steps.log.contains("unlockCopy"))
    XCTAssertEqual(record.copy?.keptReason?.hasPrefix("Fence breach"), true)
    XCTAssertTrue(steps.savedLedgers.isEmpty)
    XCTAssertEqual(steps.states?.record(for: key)?.mode, .paused(.fenceBreach))
    XCTAssertTrue(record.pausedItself)
  }

  /// ⟲ A write to an audit-only memory store is a breach too.
  func testAWriteToTheAuditOnlyStoreIsABreach() async throws {
    let steps = FakeRunSteps()
    let store = "/private/tmp/commandos-test/claude/projects/-private-tmp-x"
    steps.memory = [
      MemorySnapshot(stores: [.init(path: store, entries: nil)]),
      MemorySnapshot(stores: [.init(path: store, entries: ["a"])]),
    ]
    let record = try await run(steps)

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertEqual(record.fenceProblems.count, 1)
    XCTAssertFalse(steps.log.contains("rollBackCopy"))
  }

  /// ⟲ A clean copy that cannot be removed is kept with that reason — not a breach, no pause.
  func testCleanCopyRemovalFailureIsNotABreach() async throws {
    let steps = FakeRunSteps(failing: ["rollBackCopy"])
    let record = try await run(steps)

    XCTAssertEqual(record.outcome?.isFenceBreach, false)
    XCTAssertEqual(record.copy?.status, .kept(reason: "Copy kept: removal failed."))
    if case .completed = record.outcome?.result {} else { XCTFail("expected completed, got \(String(describing: record.outcome))") }
    XCTAssertEqual(steps.states?.record(for: key)?.mode, .on)
  }

  /// ⟲ A run that fails leaves the ledger untouched (and still removes its clean copy).
  func testFailedRunLeavesTheLedgerUntouched() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = FakeRunSteps.agent(exit: 1)
    let record = try await run(steps)

    guard case .failed = record.outcome?.result else { return XCTFail("\(String(describing: record.outcome))") }
    XCTAssertTrue(steps.savedLedgers.isEmpty)
    XCTAssertNil(steps.savedFiles[.findings])
    XCTAssertEqual(record.copy?.status, .removed)
    XCTAssertEqual(steps.states?.record(for: key)?.failuresInARow, 1)
  }

  /// ⟲ A timed-out run leaves the ledger untouched too, and counts toward the self-pause.
  func testTimedOutRunLeavesTheLedgerUntouched() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = FakeRunSteps.agent(stop: .deadline)
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.timedOut))
    XCTAssertTrue(steps.savedLedgers.isEmpty)
  }

  /// ⟲ Findings that can't be read: the report is saved, the ledger is untouched, and the outcome
  /// never says "no new findings".
  func testUnreadableFindingsStillSaveTheReport() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = FakeRunSteps.agent(report: "All clear, nothing to report.")
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.findingsUnreadable))
    XCTAssertTrue(steps.savedLedgers.isEmpty)
    let report = String(decoding: try XCTUnwrap(steps.savedFiles[.report]), as: UTF8.self)
    XCTAssertTrue(report.contains("All clear, nothing to report."), report)
    XCTAssertTrue(report.contains("could not be read"), report)
    XCTAssertTrue(record.isUnread)
  }

  /// ⟲ A watcher kill (a turn before init) that raced the CLI's own exit (`stop` nil) is still a
  /// breach, and its result never counts as a report.
  func testWatcherViolationIsABreachEvenWhenStopIsNil() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = FakeRunSteps.agent(violation: .eventBeforeInit("assistant"))
    let record = try await run(steps)

    XCTAssertEqual(record.outcome?.isFenceBreach, true)
    XCTAssertTrue(steps.savedLedgers.isEmpty)
    XCTAssertEqual(record.copy?.status, .removed, "a clean copy goes even after a watcher kill")
  }

  /// ⟲ Stop during the run: the outcome is `stopped`, even though the CLI printed a result after
  /// its SIGTERM (the post-reap sweep).
  func testStopDuringTheRunIsStoppedEvenWithALateResult() async throws {
    let steps = FakeRunSteps()
    steps.agentResult = FakeRunSteps.agent(stop: .stopRequested)
    steps.duringAgent = { $0.stop(.byOwner) }
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.stopped))
    XCTAssertEqual(record.stopRequest, .byOwner)
    XCTAssertTrue(steps.savedLedgers.isEmpty)
  }

  /// A stop while the copy is made: the agent never starts, and the copy is removed.
  func testStopBeforeSpawnNeverStartsTheAgent() async throws {
    let steps = FakeRunSteps()
    let control = PlaybookRunControl()
    steps.duringCopy = { control.stop(.forUsage) }
    let record = try await run(steps, control: control)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.stoppedForUsage))
    XCTAssertFalse(steps.log.contains("runAgent"))
    XCTAssertEqual(record.copy?.status, .removed)
  }

  /// ⟲ review-pb3 L2: a stop before the run is ready (Stop pressed during the usage refresh or the
  /// version check) ends it `stopped` before it takes a slot or makes a copy — and a step that then
  /// fails does not turn it into a failure.
  func testAStopWhileGettingReadyEndsItStoppedBeforeTheSlotOrACopy() async throws {
    // Stop during the guard's usage refresh; Stop during the version check, which then fails.
    for duringCheck in [false, true] {
      let steps = FakeRunSteps(failing: duringCheck ? ["checkCLI"] : [])
      let control = PlaybookRunControl()
      if duringCheck {
        steps.duringCheckCLI = { control.stop(.byOwner) }
      } else {
        steps.afterDecide = { states in
          control.stop(.byOwner)
          return states
        }
      }
      let record = try await run(steps, control: control)

      XCTAssertEqual(record.outcome, PlaybookRunOutcome(.stopped), "during check: \(duringCheck)")
      XCTAssertEqual(record.stopRequest, .byOwner)
      XCTAssertNil(record.copy)
      XCTAssertFalse(steps.log.contains("prepareCopy"), "\(steps.log)")
      XCTAssertFalse(record.isUnread)
      XCTAssertEqual(steps.states?.record(for: FakeRunSteps.key)?.failuresInARow, 0)
      XCTAssertNil(steps.states?.record(for: FakeRunSteps.key)?.runningRunID)
    }
  }

  // MARK: Before the slot

  /// ⟲ A15: an unreadable state.json — nothing is recorded, nothing written, nothing spent.
  func testUnreadableStateStartsNothing() async {
    let steps = FakeRunSteps()
    steps.stateReading = .unreadable("it is damaged")
    let report = await PlaybookRun.run(request(), steps: steps, control: PlaybookRunControl())

    guard case .notStarted = report else { return XCTFail("\(report)") }
    XCTAssertEqual(steps.log, ["readState"])
  }

  /// One run at a time (A7): a run already marked in flight starts nothing and uses no slot.
  func testAnotherRunInFlightStartsNothing() async {
    let other = PlaybookKey(repository: "/private/tmp/commandos-test/other", projectSubpath: "", id: "docs")
    let states = FakeRunSteps.onState().setting(PlaybookRecord(mode: .on, runningRunID: "x"), for: other)
    let steps = FakeRunSteps(states: states)
    let report = await PlaybookRun.run(request(), steps: steps, control: PlaybookRunControl())

    XCTAssertEqual(report, .notStarted(PlaybookRun.anotherRunInFlight))
    XCTAssertEqual(steps.log, ["readState"])
  }

  /// ⟲ A guard skip records why, uses the scheduled slot in the same state write, and spends nothing.
  func testGuardSkipUsesTheSlotAndSpendsNothing() async throws {
    let steps = FakeRunSteps()
    steps.decision = .skip(.usageOff)
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.skipped(reason: SkipReason.usageOff.description)))
    XCTAssertFalse(steps.log.contains("checkCLI"))
    XCTAssertFalse(steps.log.contains("prepareCopy"))
    XCTAssertEqual(steps.states?.record(for: key)?.watermark, slot)
    XCTAssertNil(steps.states?.record(for: key)?.runningRunID)
    XCTAssertFalse(record.isUnread, "a skip is quiet (D2)")
  }

  /// An unpinned CLI fails before any copy, and the scheduled slot is still used up.
  func testUnpinnedCLIFailsBeforeTheCopyAndUsesTheSlot() async throws {
    let steps = FakeRunSteps(failing: ["checkCLI"])
    let record = try await run(steps)

    guard case .failed = record.outcome?.result else { return XCTFail("\(String(describing: record.outcome))") }
    XCTAssertFalse(steps.log.contains("prepareCopy"))
    XCTAssertEqual(steps.states?.record(for: key)?.watermark, slot)
    XCTAssertEqual(steps.states?.record(for: key)?.failuresInARow, 1)
  }

  /// ⟲ Review F3: the version check gets the model the guard chose, so a Codex model its locked tool
  /// list does not cover is refused before the copy is made.
  func testTheVersionCheckGetsTheChosenModel() async throws {
    let steps = FakeRunSteps()
    steps.decision = .run(account: FakeRunSteps.account, model: "gpt-6-sol")
    _ = try await run(steps)

    XCTAssertEqual(steps.checkedModels, ["gpt-6-sol"])
  }

  /// Run Now marks the run but never moves the watermark or the scheduled-run count.
  func testRunNowLeavesTheWatermarkAlone() async throws {
    let steps = FakeRunSteps()
    _ = try await run(steps, .runNow)

    let atSpawn = try XCTUnwrap(steps.stateAtSpawn?.record(for: key))
    XCTAssertNotNil(atSpawn.runningRunID)
    XCTAssertEqual(atSpawn.watermark, Date(timeIntervalSince1970: 1_000))
    XCTAssertEqual(atSpawn.scheduledRunsOnDay, 0)
  }

  /// A copy not clean right after it was made: the run fails, the copy is kept to look at.
  func testCopyNotCleanAfterCreateFailsAndKeepsIt() async throws {
    let steps = FakeRunSteps(inspections: [dirty("! .build/x")])
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.failed(reason: "Copy not clean after create.")))
    XCTAssertFalse(steps.log.contains("runAgent"))
    XCTAssertFalse(steps.log.contains("rollBackCopy"))
    XCTAssertEqual(record.copy?.keptReason?.hasPrefix("The copy was not clean"), true)
    XCTAssertEqual(record.outcome?.isFenceBreach, false)
    XCTAssertEqual(record.fenceProblems, [])
    XCTAssertEqual(record.warnings.count, 1)
  }

  /// ⟲ §3.2: a target missing from the copy fails the run before the agent starts, and the clean
  /// copy is removed.
  func testAMissingTargetFailsBeforeTheAgent() async throws {
    let steps = FakeRunSteps()
    steps.missing = ["docs/"]
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.failed(reason: "Target not found at abc123abc123: docs/.")))
    XCTAssertFalse(steps.log.contains("runAgent"))
    XCTAssertEqual(record.copy?.status, .removed)
  }

  /// A create that failed and left something behind keeps its record (never a lost copy); one that
  /// left nothing names no copy.
  func testAFailedCreateKeepsItsRecordOnlyWhenSomethingWasLeft() async throws {
    let leaving = FakeRunSteps(failing: ["worktreeAdd"])
    leaving.createLeavesCopy = true
    let kept = try await run(leaving)
    XCTAssertEqual(kept.copy?.keptReason, "The copy could not be made and something was left behind.")
    XCTAssertFalse(leaving.log.contains("lockCopy"))

    let clean = FakeRunSteps(failing: ["worktreeAdd"])
    let none = try await run(clean)
    XCTAssertNil(none.copy)
    guard case .failed = none.outcome?.result else { return XCTFail("\(String(describing: none.outcome))") }
  }

  /// A failed lock: the copy is rolled back, never run in.
  func testLockFailureRollsTheCopyBack() async throws {
    let steps = FakeRunSteps(failing: ["lockCopy"])
    let record = try await run(steps)

    XCTAssertFalse(steps.log.contains("runAgent"))
    XCTAssertFalse(steps.log.contains("unlockCopy"))
    XCTAssertTrue(steps.log.contains("rollBackCopy"))
    XCTAssertEqual(record.copy?.status, .removed)
  }

  /// A5: when run.json cannot name the process, the CLI is killed at once.
  func testUnrecordedProcessIsKilled() async throws {
    final class Probe: @unchecked Sendable { var wasKilled = false }
    let steps = FakeRunSteps(failing: [])
    let probe = Probe()
    steps.duringAgent = { _ in }
    // Fail only the save that names the process: a step that fails every later save.
    let failingSteps = FailingProcessSave(base: steps, probe: { probe.wasKilled = $0 })
    guard case .finished(let record) = await PlaybookRun.run(request(), steps: failingSteps, control: PlaybookRunControl())
    else { return XCTFail("did not finish") }

    XCTAssertTrue(probe.wasKilled)
    XCTAssertEqual(record.outcome?.result, .failed(reason: "The audit CLI's process could not be recorded, so it was stopped."))
  }

  // MARK: Review fixes (MED-2, MED-3)

  private func pausedAfterTheGuard(_ change: @escaping (PlaybookRecord) -> PlaybookRecord) -> FakeRunSteps {
    let steps = FakeRunSteps()
    let key = self.key
    steps.afterDecide = { states in states.setting(change(states.record(for: key)!), for: key) }
    return steps
  }

  /// ⟲ MED-3: a slot at or before the watermark was used already. Under the lock nothing runs, and
  /// the watermark never moves back.
  func testAUsedSlotNeverRunsAgainNorMovesTheWatermarkBack() async throws {
    let used = Date(timeIntervalSince1970: 45_000)
    let steps = FakeRunSteps(states: FakeRunSteps.onState(watermark: used))
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.skipped(reason: PlaybookRun.slotAlreadyUsed)))
    XCTAssertFalse(steps.log.contains("prepareCopy"))
    XCTAssertEqual(steps.states?.record(for: key)?.watermark, used)
    XCTAssertNil(steps.states?.record(for: key)?.runningRunID)
  }

  /// ⟲ MED-3: paused between the guard and the slot: the run does not start.
  func testAPlaybookPausedAfterTheGuardDoesNotRun() async throws {
    let steps = pausedAfterTheGuard { $0.pausing() }
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.skipped(reason: SkipReason.notOn.description)))
    XCTAssertFalse(steps.log.contains("prepareCopy"))
    XCTAssertNil(steps.states?.record(for: key)?.runningRunID)
  }

  /// ⟲ MED-3: Pause All between the guard and the slot.
  func testPauseAllAfterTheGuardStopsTheRun() async throws {
    let steps = FakeRunSteps()
    steps.afterDecide = { $0.settingPauseAll(true, now: Date(timeIntervalSince1970: 41_000)) }
    let record = try await run(steps)

    XCTAssertEqual(record.outcome, PlaybookRunOutcome(.skipped(reason: SkipReason.pausedAll.description)))
    XCTAssertFalse(steps.log.contains("prepareCopy"))
  }

  /// ⟲ MED-3: Missing or Invalid (a scan between the guard and the slot).
  func testAMissingOrInvalidPlaybookAfterTheGuardDoesNotRun() async throws {
    let now = Date(timeIntervalSince1970: 41_000)
    for (scan, reason) in [(PlaybookScan.missing, SkipReason.missing), (.invalid, .invalid)] {
      let steps = pausedAfterTheGuard { $0.scanned(scan, now: now) }
      let record = try await run(steps)
      XCTAssertEqual(record.outcome, PlaybookRunOutcome(.skipped(reason: reason.description)))
      XCTAssertFalse(steps.log.contains("prepareCopy"))
    }
  }

  /// ⟲ A run that skips before its slot never clears another run's in-flight mark: two runs of one
  /// playbook raced past the first state read, and the other one took its slot meanwhile.
  func testASkipNeverClearsAnotherRunsMark() async throws {
    let steps = FakeRunSteps()
    let key = self.key
    steps.afterDecide = { states in
      states.setting(states.record(for: key)!.startingRun(id: "other-run", trigger: .runNow, dayKey: "d"), for: key)
    }
    steps.decision = .skip(.usageOff)
    _ = try await run(steps)

    XCTAssertEqual(steps.states?.record(for: key)?.runningRunID, "other-run")
    XCTAssertEqual(steps.states?.record(for: key)?.watermark, slot)
  }

  /// ⟲ A skipped slot older than the watermark never moves it back (A8).
  func testASkipNeverMovesTheWatermarkBack() async throws {
    let later = Date(timeIntervalSince1970: 45_000)
    let steps = FakeRunSteps(states: FakeRunSteps.onState(watermark: later))
    steps.decision = .skip(.usageOff)
    _ = try await run(steps)

    XCTAssertEqual(steps.states?.record(for: key)?.watermark, later)
  }

  /// ⟲ MED-2: run.json says the copy is removed right after step 11, before findings and ledger.
  func testTheRemovedCopyIsOnRecordBeforeTheFindings() async throws {
    let steps = FakeRunSteps()
    _ = try await run(steps)

    XCTAssertLessThan(steps.index(of: "rollBackCopy"), steps.index(of: "saved:copyRemoved"))
    XCTAssertLessThan(steps.index(of: "saved:copyRemoved"), steps.index(of: "saveFile(findings.json)"))
  }

  /// ⟲ MED-2: the outcome and the new ledger's digest are on record BEFORE the ledger is saved.
  func testThePendingLedgerIsOnRecordBeforeTheLedger() async throws {
    let steps = FakeRunSteps()
    let record = try await run(steps)

    XCTAssertLessThan(steps.index(of: "saved:pendingLedger"), steps.index(of: "saveLedger"))
    let pending = try XCTUnwrap(steps.savedRecords.first { $0.pendingLedgerDigest != nil })
    XCTAssertEqual(pending.pendingLedgerDigest, try PlaybookRunStore.ledgerDigest(try XCTUnwrap(steps.savedLedgers.last)))
    XCTAssertEqual(pending.pendingOutcome, record.outcome)
  }
}

/// Wraps fake steps so the one `saveRun` that carries a process identity fails, and reports whether
/// the control was killed while the agent ran.
private struct FailingProcessSave: PlaybookRunSteps {
  let base: FakeRunSteps
  let probe: @Sendable (Bool) -> Void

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
  func saveRun(_ record: PlaybookRunRecord) throws {
    if record.process != nil, record.outcome == nil { throw FakeRunSteps.StepFailed(step: "saveRun(process)") }
    try base.saveRun(record)
  }
  func saveFile(_ file: PlaybookRunOutputFile, _ data: Data, runID: String) throws { try base.saveFile(file, data, runID: runID) }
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
    let result = try await base.runAgent(
      launch, control: control, didStart: didStart, didRecordDescendants: didRecordDescendants)
    probe(control.wasKilledForRun)
    return result
  }
  func saveLedger(_ ledger: FindingsLedger) throws { try base.saveLedger(ledger) }
}
