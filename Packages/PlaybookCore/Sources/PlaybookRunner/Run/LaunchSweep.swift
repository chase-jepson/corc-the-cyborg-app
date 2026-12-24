import Darwin
import Foundation
import PlaybookCore
import WorktreeCore

/// What the launch sweep did.
public struct LaunchSweepResult: Equatable, Sendable {
  /// Runs found in flight from an earlier Corc, now ended (`interrupted`, or `stopped` when a
  /// stop was already on record).
  public let endedRuns: [PlaybookRunRecord]
  /// Audit CLI processes it SIGKILLed (the recorded pid; for a dead leader, its proven members).
  public let killedProcesses: [Int32]
  /// The runs' other processes it SIGKILLed (PP3, A4): recorded descendants, ones found by walking
  /// the tree again, and ones carrying a run's environment tag.
  public let killedDescendants: [Int32]
  /// Plain notes: run records it could not read, a state it could not write.
  public let notes: [String]
}

/// The launch sweep (plan §3.3, A5, C2). Only the process that holds the scheduler lock sweeps, and
/// it takes the lock BEFORE any kill: a second Corc (a Debug build) that cannot get the lock
/// sweeps nothing, so it never mistakes the first one's live audit for a crashed run. Under the lock,
/// each run still in flight is ended: the processes proven its outside the CLI are SIGKILLed first
/// (`RunTreeSweep`: recorded, re-walked, or tagged — PP3, A4), then its CLI if the recorded pid and
/// start time still match (or its group lives on without the leader), then its copy is unlocked,
/// checked against its baseline, and removed — or kept and shown in the list.
public enum LaunchSweep {
  public enum Outcome: Sendable {
    /// This process now holds the scheduler lock (keep the handle for the scheduler) and swept.
    case swept(SchedulerLockHandle, LaunchSweepResult)
    /// Another Corc holds the lock: nothing was killed, unlocked or written.
    case schedulerElsewhere
  }

  /// How long a killed CLI is waited for before its copy is touched.
  public static let killWait: Duration = .seconds(2)

  /// Takes the scheduler lock, then sweeps.
  public static func runIfScheduler(
    folder: PlaybookDataFolder, copies: some PlaybookCopyHandling, now: @escaping @Sendable () -> Date = Date.init,
    socketDirectory: String = ClaudeSocketCleanup.socketDirectory
  ) async throws -> Outcome {
    guard let lock = try SchedulerLock.tryAcquire(in: folder) else { return .schedulerElsewhere }
    return .swept(lock, await sweep(holding: lock, copies: copies, now: now, socketDirectory: socketDirectory))
  }

  /// Sweeps under a lock this process already holds.
  public static func sweep(
    holding lock: SchedulerLockHandle, copies: some PlaybookCopyHandling, now: @escaping @Sendable () -> Date = Date.init,
    killWait: Duration = LaunchSweep.killWait, socketDirectory: String = ClaudeSocketCleanup.socketDirectory
  ) async -> LaunchSweepResult {
    guard lock.isHeld else {
      return LaunchSweepResult(
        endedRuns: [], killedProcesses: [], killedDescendants: [], notes: [PlaybookStoreError.lockNotHeld.description])
    }
    let runStore = PlaybookRunStore(folder: lock.folder)
    // The one walk of every run at launch also rebuilds the held-runs index (review L5); the folders
    // are stamped before the walk. The sweep's saves below keep it current.
    let stamps = runStore.runsFolderStamps()
    let listing = runStore.allRuns()
    var notes = listing.unreadable.map { "A run record can't be read (\($0.folder.lastPathComponent)): \($0.reason)" }
    notes += listing.unlisted.map { "A folder of run records can't be listed (\($0.folder.path)): \($0.reason)" }
    do {
      if let index = HeldRunIndex(runsFolders: stamps, walk: listing) {
        try runStore.saveHeldRunIndex(index, holding: lock)
      } else {
        // A folder that can't be listed is not an empty one: no index, so every read walks every run
        // (and fails closed) until a rebuild lists them all.
        try runStore.removeHeldRunIndex(holding: lock)
      }
    } catch {
      notes.append("The held-copies index can't be saved, so every run is read for them: \(PlaybookRun.describe(error))")
    }
    var killed: [Int32] = []
    var killedDescendants: [Int32] = []
    var ended: [PlaybookRunRecord] = []
    for record in listing.records where record.isRunning {
      // A4 before the CLI's own kill: while the CLI still runs, its tree can be walked from it.
      let tree = await RunTreeSweep.killDescendants(of: record)
      killedDescendants += tree.killed
      notes += tree.notes.map { "Run \(record.runID): \($0)" }
      if let process = record.process {
        switch await RunProcessReaper.kill(process, copyRoot: record.copy?.worktree.path, wait: killWait) {
        case .gone: break
        case .killed(let leftAlone):
          killed.append(process.pid)
          if leftAlone > 0 { notes.append("Run \(record.runID): \(leftAlone) process(es) not proven the audit's were left alone.") }
        case .leftAlone(let why): notes.append("Run \(record.runID): \(why)")
        }
        RunProcessReaper.removeStaleSocket(of: process, directory: socketDirectory)
      }
      await RunProcessReaper.waitUntilGone(tree.killed, wait: killWait)
      var closed = await closeCopy(of: record, copies: copies)
      // Review L3: what the sweep could not look for stays on the run's record, not only in the log.
      closed.warnings += tree.notes
      let outcome = PlaybookRunOutcome(
        endedResult(of: record, runStore: runStore), isFenceBreach: !closed.fenceProblems.isEmpty)
      let final = closed.finished(outcome, at: now(), pausedItself: false)
      do {
        try runStore.save(final, holding: lock)
      } catch {
        notes.append("Run \(record.runID) can't be saved: \(PlaybookRun.describe(error))")
      }
      ended.append(final)
    }
    notes += await releaseGoneKeptCopies(listing.records, runStore: runStore, copies: copies, lock: lock)
    let (paused, stateNote) = settleState(holding: lock, records: listing.records, ended: ended)
    if let stateNote { notes.append(stateNote) }
    let endedRuns = ended.map { record in
      guard paused.contains(record.runID), let outcome = record.outcome else { return record }
      let marked = record.finished(outcome, at: record.endedAt ?? now(), pausedItself: true)
      try? runStore.save(marked, holding: lock)
      return marked
    }
    return LaunchSweepResult(
      endedRuns: endedRuns, killedProcesses: killed, killedDescendants: killedDescendants, notes: notes)
  }

  /// What a run in flight ends as: `completed` when its ledger already holds its findings (the
  /// digest it recorded before saving the ledger matches the file), else the stop on record, else
  /// `interrupted`.
  private static func endedResult(of record: PlaybookRunRecord, runStore: PlaybookRunStore) -> PlaybookRunResult {
    if let pending = record.pendingOutcome, let digest = record.pendingLedgerDigest,
      runStore.ledgerDigestOnDisk(for: record.playbook) == digest
    {
      return pending.result
    }
    return record.stopRequest?.result ?? .interrupted
  }

  /// Unlocks the copy (its CLI is already gone), checks it against the baseline the run saved, then
  /// removes it — or keeps it, as a breach when it changed, or because removal failed. A copy whose
  /// folder is gone and that git no longer lists was already removed (a crash after step 11) or never
  /// made (a crash before `git worktree add`; its leftover branch goes): not a breach.
  private static func closeCopy(of record: PlaybookRunRecord, copies: some PlaybookCopyHandling) async
    -> PlaybookRunRecord
  {
    guard let copy = record.copy, copy.status == .making || copy.status == .inUse else { return record }
    var record = record
    var info = stat()
    if lstat(copy.worktree.path, &info) != 0, errno == ENOENT, (try? await copies.isListed(copy.worktree)) == false {
      try? await copies.deleteLeftoverBranch(copy.worktree)
      return record.withCopyStatus(.removed)
    }
    try? await copies.unlock(copy.worktree, owner: copy.ownerID)
    if let baseline = copy.baseline {
      do {
        let after = try await copies.inspect(copy.worktree)
        record.fenceProblems = CopyFence.problems(baseline: baseline, after: after, copy: copy.worktree)
      } catch {
        record.fenceProblems = ["The copy could not be checked after the run: \(PlaybookRun.describe(error))"]
      }
      guard record.fenceProblems.isEmpty else {
        return record.withCopyStatus(.kept(reason: "Fence breach: " + record.fenceProblems.joined(separator: " ")))
      }
    }
    do {
      try await copies.rollBack(copy.worktree)
      return record.withCopyStatus(.removed)
    } catch {
      // A copy recorded but never made (a crash before `git worktree add`) has nothing to keep.
      guard FileManager.default.fileExists(atPath: copy.worktree.path) else { return record.withCopyStatus(.removed) }
      return record.withCopyStatus(.kept(reason: "Copy kept: removal failed."))
    }
  }

  /// A finished run's kept copy that is gone — no folder, and git no longer lists it — was removed
  /// outside the run: by a second Corc's Worktrees sheet before review L7, or by hand and then
  /// pruned. A copy git still lists as prunable stays kept: "prunable" only means its folder is missing
  /// now, as it is while its volume isn't mounted or after it was moved, and it may come back (review
  /// HIGH-1). Its record
  /// is marked `removedLater`, as `closeCopy` marks a gone copy of a run in flight, so it no longer
  /// reads as kept for good. Its branch stays: a kept copy's branch may hold what it was kept for. Any
  /// doubt (the folder is there, git lists it, git can't say) leaves the record kept. Returns notes.
  private static func releaseGoneKeptCopies(
    _ records: [PlaybookRunRecord], runStore: PlaybookRunStore, copies: some PlaybookCopyHandling,
    lock: SchedulerLockHandle
  ) async -> [String] {
    var notes: [String] = []
    for record in records where !record.isRunning {
      guard let copy = record.copy, copy.keptReason != nil else { continue }
      var info = stat()
      guard lstat(copy.worktree.path, &info) != 0, errno == ENOENT, (try? await copies.isListed(copy.worktree)) == false
      else { continue }
      do {
        try runStore.save(record.withCopyStatus(.removedLater), holding: lock)
        notes.append("Run \(record.runID)'s kept copy is gone, so its record now says it was removed.")
      } catch {
        notes.append("Run \(record.runID)'s kept copy is gone, but its record can't be saved: \(PlaybookRun.describe(error))")
      }
    }
    return notes
  }

  /// Every playbook `state.json` still marks running is finished: with the outcome its record now
  /// has, or `interrupted` when it has no readable record. Returns the run ids whose end paused their
  /// playbook, and a note when the state could not be written.
  private static func settleState(
    holding lock: SchedulerLockHandle, records: [PlaybookRunRecord], ended: [PlaybookRunRecord]
  ) -> (Set<String>, String?) {
    let outcomes = Dictionary(
      (records.filter { !$0.isRunning } + ended).compactMap { record in record.outcome.map { (record.runID, $0) } }
    ) { first, _ in first }
    let paused = Box<Set<String>>()
    do {
      try PlaybookStateStore(folder: lock.folder).update(holding: lock) { states in
        var settled = states
        var pausedRuns = Set<String>()
        for entry in states.entries {
          guard let runID = entry.record.runningRunID else { continue }
          let after = entry.record.finishingRun(outcomes[runID] ?? PlaybookRunOutcome(.interrupted))
          if !entry.record.isSelfPaused, after.isSelfPaused { pausedRuns.insert(runID) }
          settled = settled.setting(after, for: entry.key)
        }
        paused.set(pausedRuns)
        return settled
      }
      return (paused.value ?? [], nil)
    } catch {
      return ([], "The Playbooks state can't be updated: \(PlaybookRun.describe(error))")
    }
  }
}
