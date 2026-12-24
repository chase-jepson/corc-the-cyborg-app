import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// One run, step by step (plan §3.3). The order is the safety:
///
/// 1. read the playbook → 2. account + spend guard → 3. pinned CLI check. A skip or failure here
///    spends nothing; it is recorded, and a scheduled slot is used up (no retry every tick).
/// 4. `run.json` is made, then the slot is taken in ONE `state.json` write, before anything spends: a
///    crash after this never re-runs the slot.
/// 5. The copy is recorded in `run.json` with its owner UUID BEFORE `git worktree add` (O10), then
///    locked under that UUID.
/// 6. The copy must be clean. 7. The prompt; the audit-only memory stores are snapshotted.
/// 8–9. The CLI starts; its pid, group and start time are saved at once (A5). It is bounded by the
///    time limit and by `PlaybookRunControl`.
/// 10. The fence check. 11. Unlock; a clean copy is removed, a dirty one kept (breach).
/// 12. Findings → ledger, only for a run that completed with a readable block and no breach.
/// 13. `run.json` gets the outcome, then `state.json`.
///
/// Every exit after step 4 goes through the same end, so no run is left marked running by this
/// process. A crash anywhere leaves `run.json` + `state.json` for the launch sweep (A5).
public enum PlaybookRun {
  /// `didMarkRunning` is called once the run took its slot and marked itself running in `state.json`
  /// (step 4), so a caller that shows the state can show it then, not at its next poll.
  public static func run(
    _ request: PlaybookRunRequest, steps: some PlaybookRunSteps, control: PlaybookRunControl,
    didMarkRunning: @escaping @Sendable () -> Void = {}
  ) async -> PlaybookRunReport {
    let states: PlaybookStates
    switch steps.readState() {
    case .unreadable(let reason): return .notStarted(PlaybookStoreError.unreadableState(reason).description)
    case .readable(let current): states = current
    }
    guard states.runningKey == nil else { return .notStarted(anotherRunInFlight) }
    guard request.trigger == .runNow || request.slot != nil else {
      return .notStarted("A scheduled run needs the slot it takes.")
    }
    switch await prepare(request, steps: steps, states: states, control: control) {
    case .stopped(let playbook, let outcome):
      return endBeforeStart(
        request, steps: steps, playbook: playbook, outcome: outcome, stopRequest: control.stopReason)
    case .ready(let playbook, let account, let model, let version):
      return await audit(
        Context(
          request: request, steps: steps, control: control, playbook: playbook, account: account, model: model,
          cliVersion: version, didMarkRunning: didMarkRunning))
    }
  }

  static let anotherRunInFlight = "Another playbook run is in flight."

  // MARK: Steps 1–3

  private enum Preparation {
    case ready(PlaybookDefinition, Subscription, String, String)
    case stopped(PlaybookDefinition?, PlaybookRunOutcome)
  }

  /// A Stop (or quit) that comes while the run gets ready is honored at each step: the run ends
  /// `stopped` before it takes its slot or makes a copy, and a step that fails after the Stop does
  /// not turn it into a failure (which would notify and count toward the self-pause).
  private static func prepare(
    _ request: PlaybookRunRequest, steps: some PlaybookRunSteps, states: PlaybookStates, control: PlaybookRunControl
  ) async -> Preparation {
    let playbook: PlaybookDefinition
    do {
      playbook = try steps.readPlaybook()
    } catch {
      return .stopped(nil, PlaybookRunOutcome(.skipped(reason: "The playbook can't be read: \(describe(error))")))
    }
    let account: Subscription
    let model: String
    let decision = await steps.decide(playbook, states: states)
    if let stop = control.stopReason { return .stopped(playbook, PlaybookRunOutcome(stop.result)) }
    switch decision {
    case .skip(let reason): return .stopped(playbook, PlaybookRunOutcome(.skipped(reason: reason.description)))
    case .run(let chosen, let chosenModel):
      account = chosen
      model = chosenModel
    }
    do {
      let version = try await steps.checkCLI(account: account, model: model)
      if let stop = control.stopReason { return .stopped(playbook, PlaybookRunOutcome(stop.result)) }
      return .ready(playbook, account, model, version)
    } catch {
      if let stop = control.stopReason { return .stopped(playbook, PlaybookRunOutcome(stop.result)) }
      return .stopped(playbook, PlaybookRunOutcome(.failed(reason: describe(error))))
    }
  }

  /// A skip, failure or stop before the slot is taken: recorded, and a scheduled slot is used up in
  /// the same state write (A8: a skip consumes the slot; a failure counts toward the self-pause, D9;
  /// a stop does not). `stopRequest`: the stop that ended it, kept in the record.
  private static func endBeforeStart(
    _ request: PlaybookRunRequest, steps: some PlaybookRunSteps, playbook: PlaybookDefinition?,
    outcome: PlaybookRunOutcome, stopRequest: PlaybookStopReason? = nil
  ) -> PlaybookRunReport {
    let started = steps.now()
    let runID: String
    do {
      runID = try steps.makeRun(startedAt: started)
    } catch {
      return .notStarted("The run's folder can't be made: \(describe(error))")
    }
    var record = PlaybookRunRecord(
      runID: runID, playbook: request.key, projectFolder: request.project.path, trigger: request.trigger,
      slot: request.slot, startedAt: started)
    record.playbookName = playbook?.name
    if let stopRequest, outcome.result == stopRequest.result { record.stopRequest = stopRequest }
    let ended = record.finished(outcome, at: steps.now(), pausedItself: false)
    do {
      try steps.saveRun(ended)
    } catch {
      return .notStarted("The run's record can't be saved: \(describe(error))")
    }
    let key = request.key
    let slot = request.slot
    let paused = Flag()
    let stateNote = attempt {
      try steps.updateState { states in
        let current = states.record(for: key) ?? .discovered
        let used = slot.map { advancing(current, to: $0) } ?? current
        // This run never marked itself running. A mark here is another run of this playbook that
        // took its slot since this one read the state: it stays, and only the slot is used.
        let after = current.runningRunID == nil ? used.finishingRun(outcome) : used
        paused.set(!current.isSelfPaused && after.isSelfPaused)
        return states.setting(after, for: key)
      }
    }
    return .finished(closing(ended, steps: steps, outcome: outcome, paused: paused.value, stateNote: stateNote))
  }

  // MARK: Steps 4–13

  private struct Context: Sendable {
    let request: PlaybookRunRequest
    let steps: any PlaybookRunSteps
    let control: PlaybookRunControl
    let playbook: PlaybookDefinition
    let account: Subscription
    let model: String
    let cliVersion: String
    let didMarkRunning: @Sendable () -> Void
  }

  private static func audit(_ context: Context) async -> PlaybookRunReport {
    let steps = context.steps
    let request = context.request
    if let stop = context.control.stopReason {
      return endBeforeStart(
        request, steps: steps, playbook: context.playbook, outcome: PlaybookRunOutcome(stop.result), stopRequest: stop)
    }
    let started = steps.now()
    let runID: String
    do {
      runID = try steps.makeRun(startedAt: started)
    } catch {
      return .notStarted("The run's folder can't be made: \(describe(error))")
    }
    var record = PlaybookRunRecord(
      runID: runID, playbook: request.key, projectFolder: request.project.path, trigger: request.trigger,
      slot: request.slot, startedAt: started)
    record.playbookName = context.playbook.name
    record.account = context.account
    record.model = context.model
    record.cliVersion = context.cliVersion

    // Step 4: the slot is taken before anything spends.
    do {
      try steps.saveRun(record)
      try takeSlot(request, runID: runID, steps: steps)
    } catch PlaybookRunError.slotRefused(let reason) {
      // Under the lock the slot was used already, or the playbook may no longer run on a schedule:
      // nothing runs, and the state is as it was.
      let ended = record.finished(PlaybookRunOutcome(.skipped(reason: reason)), at: steps.now(), pausedItself: false)
      try? steps.saveRun(ended)
      return .finished(ended)
    } catch {
      // Nothing was taken or spent: the record closes, the state is as it was.
      let reason = "The run's slot can't be taken: \(describe(error))"
      let ended = record.finished(PlaybookRunOutcome(.failed(reason: reason)), at: steps.now(), pausedItself: false)
      try? steps.saveRun(ended)
      return .finished(ended)
    }
    context.didMarkRunning()
    // A stop that came while the slot was taken: the run ends before it makes a copy.
    if let stop = context.control.stopReason {
      record.stopRequest = stop
      return .finished(finish(context, record: record, outcome: PlaybookRunOutcome(stop.result)))
    }
    let (outcome, audited, report) = await auditCopy(context, record: record)
    // Step 12's report.md, before the record is final: a crash after it never loses the report. Both
    // end at the same time, so the report's duration is the one the window shows (QA pass 4 LOW-5).
    let endedAt = steps.now()
    let header = audited.finished(outcome, at: endedAt, pausedItself: false)
    let text = RunReportText.make(record: header, agentReport: report, timeZone: request.timeZone)
    try? steps.saveFile(.report, Data(text.utf8), runID: runID)
    return .finished(finish(context, record: audited, outcome: outcome, endedAt: endedAt))
  }

  private static func takeSlot(_ request: PlaybookRunRequest, runID: String, steps: some PlaybookRunSteps) throws {
    let key = request.key
    let slot = request.slot
    let trigger = request.trigger
    let dayKey = request.dayKey
    try steps.updateState { states in
      guard states.runningKey == nil else { throw PlaybookRunError.anotherRunInFlight }
      let current = states.record(for: key) ?? .discovered
      guard let slot else {
        return states.setting(current.startingRun(id: runID, trigger: trigger, dayKey: dayKey), for: key)
      }
      // Exactly once (§3.10, A7, A8): the guard read the state seconds ago. Under the lock, a slot
      // at or before the watermark is used, and only an On, readable playbook with Pause All off
      // runs on a schedule.
      if let reason = refusal(of: slot, for: current, in: states) { throw PlaybookRunError.slotRefused(reason) }
      return states.setting(current.takingSlot(slot, runID: runID, dayKey: dayKey), for: key)
    }
  }

  /// Why a scheduled run may not take `slot` now; nil when it may.
  static func refusal(of slot: Date, for record: PlaybookRecord, in states: PlaybookStates) -> String? {
    if let watermark = record.watermark, slot <= watermark { return slotAlreadyUsed }
    if states.isPauseAll { return SkipReason.pausedAll.description }
    if record.isMissing { return SkipReason.missing.description }
    if record.isInvalid { return SkipReason.invalid.description }
    if record.mode != .on { return SkipReason.notOn.description }
    return nil
  }

  static let slotAlreadyUsed = "This slot was already used."

  /// The watermark moves to `slot` only forward: an older slot never takes it back (A8).
  static func advancing(_ record: PlaybookRecord, to slot: Date) -> PlaybookRecord {
    guard let watermark = record.watermark, watermark >= slot else { return record.settingWatermark(to: slot) }
    return record
  }

  /// Steps 5–12. Returns the outcome, the record as it stands, and the agent's report text if any.
  private static func auditCopy(
    _ context: Context, record start: PlaybookRunRecord
  ) async -> (PlaybookRunOutcome, PlaybookRunRecord, String?) {
    let steps = context.steps
    var record = start
    let owner = UUID()

    // Step 5: recorded before it exists (O10), then locked under the run's own UUID.
    let attempted = Box<CreatedWorktree>()
    let base = record
    let copy: CreatedWorktree
    do {
      copy = try await steps.createCopy { worktree in
        attempted.set(worktree)
        try steps.saveRun(base.withCopy(PlaybookRunCopy(ownerID: owner, worktree: worktree, status: .making)))
      }
    } catch {
      // A failed create that left our folder or branch behind keeps its record, so the leftover is
      // never a lost copy; one that left nothing names no copy.
      let leftover = attempted.value.flatMap { worktree in
        steps.createLeftCopyBehind(error)
          ? PlaybookRunCopy(
            ownerID: owner, worktree: worktree,
            status: .kept(reason: "The copy could not be made and something was left behind."))
          : nil
      }
      return (failure("The copy can't be made: \(describe(error))"), record.withCopy(leftover), nil)
    }
    record = record.withCopy(PlaybookRunCopy(ownerID: owner, worktree: copy, status: .making))
    record.commit = copy.baseCommit
    do {
      try await steps.lockCopy(copy, owner: owner)
    } catch {
      record = record.withCopyStatus(await release(copy, owner: owner, steps: steps, isLocked: false))
      return (failure("The copy can't be locked: \(describe(error))"), record, nil)
    }
    record = record.withCopyStatus(.inUse)
    try? steps.saveRun(record)

    // Step 6: clean after create, or the run fails and the copy is kept to look at.
    let baseline: CopySnapshot
    do {
      baseline = try await steps.inspectCopy(copy)
    } catch {
      let status = await release(copy, owner: owner, steps: steps, isLocked: true, keep: "The copy could not be checked.")
      return (failure("The copy can't be checked: \(describe(error))"), record.withCopyStatus(status), nil)
    }
    let dirty = CopyFence.baselineProblems(baseline, copy: copy)
    guard dirty.isEmpty else {
      // Not a breach: nothing ran yet. A post-checkout hook or an odd checkout left it this way.
      let keep = "The copy was not clean after it was made: " + dirty.joined(separator: " ")
      let status = await release(copy, owner: owner, steps: steps, isLocked: true, keep: keep)
      record.warnings += dirty
      return (failure("Copy not clean after create."), record.withCopyStatus(status), nil)
    }
    record.copy?.baseline = baseline
    try? steps.saveRun(record)
    let missing = steps.missingTargets(context.playbook.targets, in: copy)
    guard missing.isEmpty else {
      let status = await release(copy, owner: owner, steps: steps, isLocked: true)
      let names = missing.map(PlainTextLine.cleaned).joined(separator: ", ")
      return (failure("Target not found at \(copy.baseCommit.prefix(12)): \(names)."), record.withCopyStatus(status), nil)
    }

    // Step 7: the prompt, and the audit-only stores before the run.
    let prompt: AuditPrompt
    let ledger: FindingsLedger
    do {
      ledger = try steps.readLedger()
      prompt = try steps.buildPrompt(context.playbook, commit: copy.baseCommit, ledger: ledger)
      try steps.saveFile(.prompt, Data(prompt.text.utf8), runID: record.runID)
    } catch {
      let status = await release(copy, owner: owner, steps: steps, isLocked: true)
      return (failure(describe(error)), record.withCopyStatus(status), nil)
    }
    let memoryBefore = steps.snapshotMemory(copy: copy, account: context.account)

    // Steps 8–9.
    if let reason = context.control.stopReason {
      let status = await release(copy, owner: owner, steps: steps, isLocked: true)
      record.stopRequest = reason
      return (PlaybookRunOutcome(reason.result), record.withCopyStatus(status), nil)
    }
    let (agentEnd, ran) = await runAgent(context, record: record, copy: copy, prompt: prompt)
    record = ran

    // Step 10: the fence check.
    var found: [FenceProblem]
    do {
      found = CopyFence.problems(baseline: baseline, after: try await steps.inspectCopy(copy), copy: copy)
        .map(FenceProblem.changed)
    } catch {
      found = [.unchecked("The copy could not be checked after the run: \(describe(error))", subject: "the run's copy")]
    }
    found += AuditMemoryStores.check(
      before: memoryBefore, after: steps.snapshotMemory(copy: copy, account: context.account))
    let problems = found.map(\.text)
    record.fenceProblems = problems

    // Step 11: unlock; a clean copy goes, a dirty one stays.
    let keep = problems.isEmpty ? nil : "Fence breach: " + problems.joined(separator: " ")
    record = record.withCopyStatus(await release(copy, owner: owner, steps: steps, isLocked: true, keep: keep))
    // At once: a crash or quit after this must not send the launch sweep to check a copy that is gone.
    try? steps.saveRun(record)

    // Step 12.
    switch agentEnd {
    case .ended(let outcome):
      return (PlaybookRunOutcome(outcome.result, isFenceBreach: outcome.isFenceBreach || !problems.isEmpty), record, nil)
    case .report(let result):
      guard found.isEmpty else {
        let reason = FenceProblem.unrecordedReason(found)
        return (PlaybookRunOutcome(.failed(reason: reason), isFenceBreach: true), record, result.report)
      }
      let (outcome, noted) = recordFindings(result.report ?? "", context: context, record: record, ledger: ledger,
        prompt: prompt, copy: copy)
      return (outcome, noted, result.report)
    }
  }

  /// Steps 8–9: the CLI, its identity saved at spawn, its log saved when it ends. The run's
  /// environment tag is in the record before the CLI starts, and each descendant the tree watch
  /// records is saved as it appears (PP3, A4), so the launch sweep can find them after a crash.
  private static func runAgent(
    _ context: Context, record: PlaybookRunRecord, copy: CreatedWorktree, prompt: AuditPrompt
  ) async -> (AgentEnd, PlaybookRunRecord) {
    let steps = context.steps
    let control = context.control
    var record = record
    let tree = RunProcessTree(environmentTag: UUID().uuidString)
    record.processTree = tree
    let launch = AgentLaunch(
      account: context.account, model: context.model, cliVersion: context.cliVersion,
      launchDirectory: URL(fileURLWithPath: copy.launchDirectory, isDirectory: true), prompt: Data(prompt.text.utf8),
      timeLimit: steps.timeLimit(for: context.playbook), environmentTag: tree.environmentTag, runID: record.runID,
      copyFolder: URL(fileURLWithPath: copy.path, isDirectory: true))
    let beforeSpawn = record
    // The record as the CLI's thread last saved it: the hooks come one at a time, in order.
    let latest = Box<PlaybookRunRecord>()
    latest.set(beforeSpawn)
    let unrecorded = Box<String>()
    let saveFromAgent: @Sendable (PlaybookRunRecord, String) -> Void = { next, failureReason in
      latest.set(next)
      do {
        try steps.saveRun(next)
      } catch {
        // A5, PP3: a process that is not on record could outlive a crash unseen. The run stops now.
        if unrecorded.value == nil { unrecorded.set(failureReason) }
        control.killForRun()
      }
    }
    let agent: AgentRunResult
    do {
      agent = try await steps.runAgent(
        launch, control: control,
        didStart: { identity in
          var started = latest.value ?? beforeSpawn
          started.process = identity
          saveFromAgent(started, "The audit CLI's process could not be recorded, so it was stopped.")
        },
        didRecordDescendants: { descendants in
          var current = latest.value ?? beforeSpawn
          current.processTree = current.processTree?.recording(descendants)
          saveFromAgent(current, "A process the audit CLI started could not be recorded, so the run was stopped.")
        })
    } catch {
      return (.ended(failure(describe(error))), record)
    }
    record.process = agent.identity
    record.processTree = latest.value?.processTree ?? tree
    record.stopRequest = control.stopReason
    record.permissionDenials = agent.result?.deniedTools ?? []
    try? steps.saveFile(.agentLog, agent.log, runID: record.runID)
    try? steps.saveRun(record)
    if let reason = unrecorded.value {
      return (.ended(failure(reason)), record)
    }
    return (AgentVerdict.end(of: agent, stopReason: control.stopReason), record)
  }

  /// Step 12: parse, diff, save `findings.json`, then the ledger. Anything unreadable leaves the
  /// ledger as it was and never says "no new findings".
  private static func recordFindings(
    _ report: String, context: Context, record: PlaybookRunRecord, ledger: FindingsLedger, prompt: AuditPrompt,
    copy: CreatedWorktree
  ) -> (PlaybookRunOutcome, PlaybookRunRecord) {
    var record = record
    let reported: [ReportedFinding]
    switch FindingsBlock.parse(report: report) {
    case .unreadable(let reason):
      record.warnings.append(reason)
      return (PlaybookRunOutcome(.findingsUnreadable), record)
    case .readable(let findings, let warnings):
      reported = findings
      record.warnings += warnings
    }
    let diff: FindingsDiffResult
    do {
      diff = try FindingsDiff.diff(
        ledger: ledger, reported: reported, sentIDs: Set(prompt.sentFindingIDs), runID: record.runID,
        pathRoots: [copy.launchDirectory, copy.path, context.request.project.path])
    } catch {
      record.warnings.append(describe(error))
      return (PlaybookRunOutcome(.findingsUnreadable), record)
    }
    record.warnings += diff.warnings
    let completed = PlaybookRunOutcome(.completed(diff.counts))
    do {
      let saved = SavedRunFindings(diff)
      try context.steps.saveFile(.findings, try PlaybookJSON.encoder().encode(saved), runID: record.runID)
      // Two phases: the record names the outcome and the new ledger's digest first, then the ledger
      // is saved. A crash between leaves either the old ledger (digest differs → interrupted) or
      // the new one (digest matches → completed), never findings the record does not account for.
      var pending = record
      pending.pendingOutcome = completed
      pending.pendingLedgerDigest = try PlaybookRunStore.ledgerDigest(diff.ledger)
      try context.steps.saveRun(pending)
      record = pending
    } catch {
      return (failure("The findings can't be saved: \(describe(error))"), record)
    }
    do {
      try context.steps.saveLedger(diff.ledger)
    } catch {
      record.pendingOutcome = nil
      record.pendingLedgerDigest = nil
      return (failure("The findings can't be saved: \(describe(error))"), record)
    }
    return (completed, record)
  }

  /// Step 13: `run.json` first, then `state.json` — after a crash between the two, the launch sweep
  /// finds the state still running and the record already final, and applies the record's outcome.
  private static func finish(
    _ context: Context, record: PlaybookRunRecord, outcome: PlaybookRunOutcome, endedAt: Date? = nil
  ) -> PlaybookRunRecord {
    let steps = context.steps
    let ended = record.finished(outcome, at: endedAt ?? steps.now(), pausedItself: false)
    try? steps.saveRun(ended)
    let key = context.request.key
    let runID = record.runID
    let paused = Flag()
    let stateNote = attempt {
      try steps.updateState { states in
        guard let current = states.record(for: key), current.runningRunID == runID else { return states }
        let after = current.finishingRun(outcome)
        paused.set(!current.isSelfPaused && after.isSelfPaused)
        return states.setting(after, for: key)
      }
    }
    return closing(ended, steps: steps, outcome: outcome, paused: paused.value, stateNote: stateNote)
  }

  /// The final record once the state is written: whether the run paused its playbook, and a note when
  /// the state could not be written.
  private static func closing(
    _ ended: PlaybookRunRecord, steps: some PlaybookRunSteps, outcome: PlaybookRunOutcome, paused: Bool,
    stateNote: String?
  ) -> PlaybookRunRecord {
    guard paused || stateNote != nil else { return ended }
    var closed = ended.finished(outcome, at: ended.endedAt ?? steps.now(), pausedItself: paused)
    if let stateNote { closed.warnings.append("The playbook's state can't be saved: \(stateNote)") }
    try? steps.saveRun(closed)
    return closed
  }

  // MARK: Helpers

  /// Unlocks a copy, then removes it — or keeps it, for `keep`'s reason or because removal failed.
  private static func release(
    _ copy: CreatedWorktree, owner: UUID, steps: some PlaybookRunSteps, isLocked: Bool, keep: String? = nil
  ) async -> PlaybookCopyStatus {
    if isLocked { try? await steps.unlockCopy(copy, owner: owner) }
    if let keep { return .kept(reason: keep) }
    do {
      try await steps.rollBackCopy(copy)
      return .removed
    } catch {
      return .kept(reason: "Copy kept: removal failed.")
    }
  }

  private static func failure(_ reason: String) -> PlaybookRunOutcome {
    PlaybookRunOutcome(.failed(reason: reason))
  }

  /// nil when `body` succeeded; else its error, described.
  private static func attempt(_ body: () throws -> Void) -> String? {
    do {
      try body()
      return nil
    } catch {
      return describe(error)
    }
  }

  /// The plain reason an error carries: WorktreeCore's and the audit command's own messages, a
  /// localized description, or the error's own description.
  static func describe(_ error: Error) -> String {
    switch error {
    case let error as AuditCommandError: return error.message
    case let error as WorktreeError: return error.message
    case let error as LocalizedError: return error.errorDescription ?? String(describing: error)
    default: return String(describing: error)
    }
  }
}

public enum PlaybookRunError: Error, Equatable, Sendable, CustomStringConvertible {
  case anotherRunInFlight
  /// Under the lock, a scheduled run may not take its slot (used already, not On, Pause All, …).
  case slotRefused(String)

  public var description: String {
    switch self {
    case .anotherRunInFlight: PlaybookRun.anotherRunInFlight
    case .slotRefused(let reason): reason
    }
  }
}

/// A completed run's findings by section (`findings.json`): what the Playbooks window shows for the
/// run. `FindingsDiffResult` itself is not `Codable`.
public struct SavedRunFindings: Codable, Equatable, Sendable {
  public let new: [LedgerFinding]
  public let reopened: [LedgerFinding]
  public let stillOpen: [LedgerFinding]
  public let resolved: [LedgerFinding]
  public let notRechecked: [LedgerFinding]
  public let notSent: [LedgerFinding]
  public let warnings: [String]

  public init(_ diff: FindingsDiffResult) {
    new = diff.new
    reopened = diff.reopened
    stillOpen = diff.stillOpen
    resolved = diff.resolved
    notRechecked = diff.notRechecked
    notSent = diff.notSent
    warnings = diff.warnings
  }
}
