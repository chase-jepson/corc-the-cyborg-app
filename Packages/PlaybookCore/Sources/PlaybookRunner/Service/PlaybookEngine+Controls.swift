import Foundation
import PlaybookCore
import SessionAllocation

/// What Run Now would use (plan §3.8), shown before it starts.
public struct PlaybookRunNowFacts: Equatable, Sendable {
  /// nil: this Mac has no account the playbook may use.
  public let account: Subscription?
  public let model: String
  /// The run's time limit, which Run Now's confirm names as Turn On's does (QA pass 5 B8).
  public let timeLimitMinutes: Int
  public let quota: LaunchQuota?
  /// The spend lines these facts come from: Run Now passes it back, so the run refuses an edit made
  /// after the confirm (review L4).
  public let spendLinesHash: String
}

/// One run's report and findings (the window's selected run).
public struct PlaybookRunDetailFacts: Equatable, Sendable {
  public let record: PlaybookRunRecord
  public let report: String?
  /// nil unless the run completed with its findings recorded.
  public let findings: SavedRunFindings?
  public let folder: URL
}

/// The window's controls (plan §3.10 manual fallback, §3.11). Every state change is one
/// `state.json` write under the scheduler lock; without the lock nothing changes.
extension PlaybookEngine {
  // MARK: Run Now and Stop

  /// Queues a Run Now (one run at a time); returns once it is queued or started. Required:
  /// `confirmedSpendLinesHash`, the confirm's `PlaybookRunNowFacts.spendLinesHash` — the run reads the
  /// file at start and skips, spending nothing, when its spend lines differ (review L4). There is no
  /// unchecked Run Now.
  public func runNow(_ key: PlaybookKey, confirmedSpendLinesHash: String) async throws {
    guard await acquireLock() != nil else { throw PlaybookServiceError.schedulerElsewhere }
    if case .unreadable(let reason) = stateStore.read() {
      throw PlaybookServiceError.failed(PlaybookStoreError.unreadableState(reason).description)
    }
    _ = try runnable(key)
    guard !isQueuedOrRunning(key) else { throw PlaybookServiceError.alreadyQueued }
    guard let project = projectFolder(for: key) else { throw PlaybookServiceError.notListed }
    // After the Run Nows already waiting, before the scheduled runs: Chase asked for this one.
    let index = queue.firstIndex { $0.trigger == .scheduled } ?? queue.endIndex
    queue.insert(
      QueuedRun(
        key: key, trigger: .runNow, slot: nil, project: project, confirmedSpendLinesHash: confirmedSpendLinesHash),
      at: index)
    drain()
    await rebuildNow()
  }

  /// Ends the run in flight (SIGTERM, then SIGKILL; recorded `stopped`), or drops a queued run. A
  /// dropped scheduled run uses its slot (a quiet skipped record), so the next tick does not queue
  /// the same slot again (review HIGH-1).
  public func stop(_ key: PlaybookKey) async throws {
    if let index = queue.firstIndex(where: { $0.key == key }) {
      let dropped = queue.remove(at: index)
      if dropped.trigger == .scheduled, let slot = dropped.slot, let lock, lock.isHeld {
        await useSlot(key, slot: slot, reason: Self.stoppedBeforeStartReason, now: dependencies.clock(), lock: lock)
      }
      await rebuildNow()
      return
    }
    if let running = current, running.key == key {
      running.control.stop(.byOwner)
      return
    }
    if stateStore.read().states?.record(for: key)?.runningRunID != nil, lock?.isHeld != true {
      throw PlaybookServiceError.schedulerElsewhere
    }
  }

  /// What Run Now would use: the account and model, and that account's usage now. nil when the
  /// playbook cannot run.
  public func runNowFacts(for key: PlaybookKey) async -> PlaybookRunNowFacts? {
    guard let definition = try? runnable(key) else { return nil }
    let reading = await dependencies.usage.reading(refreshing: false)
    let account = PlaybookAccountChooser.runNowAccount(
      for: definition.account, provider: definition.provider, accounts: dependencies.accounts, quotas: reading.quotas)
    return PlaybookRunNowFacts(
      account: account, model: definition.resolvedModel, timeLimitMinutes: definition.timeLimitMinutes,
      quota: account.flatMap { reading.quotas[$0] }, spendLinesHash: definition.spendLinesHash)
  }

  /// The playbook's definition when it may run at all; else why not.
  func runnable(_ key: PlaybookKey) throws -> PlaybookDefinition {
    guard let playbook = listed(key)?.playbook else {
      if scanned?.projects.contains(where: { $0.playbooks.contains { $0.key == key } }) == true {
        throw PlaybookServiceError.cannotRun("This playbook's project cannot run playbooks from here.")
      }
      throw PlaybookServiceError.notListed
    }
    switch playbook.result {
    case .invalid(let reason): throw PlaybookServiceError.cannotRun("An invalid playbook never runs: \(reason)")
    case .valid(let definition):
      guard definition.provider != .codex || PlaybookTunables.isCodexAllowed else {
        throw PlaybookServiceError.cannotRun(SkipReason.codexOff.description)
      }
      return definition
    }
  }

  // MARK: Modes

  public func pause(_ key: PlaybookKey) async throws {
    try await changeRecord(key) { record, _ in record.pausing() }
  }

  public func resume(_ key: PlaybookKey) async throws {
    try await changeRecord(key) { record, now in record.resuming(now: now) }
  }

  /// Approves the spend lines the list shows and sets the watermark to now (A8). Only from Off.
  public func turnOn(_ key: PlaybookKey) async throws {
    let definition = try runnable(key)
    let (hash, written) = (definition.spendLinesHash, definition.unresolvedSpendLinesHash)
    try await changeRecord(key) { record, now in
      record.mode == .off ? record.turningOn(now: now, spendHash: hash, unresolvedSpendHash: written) : record
    }
  }

  public func turnOff(_ key: PlaybookKey) async throws {
    try await changeRecord(key) { record, _ in record.turningOff() }
  }

  /// Approves the spend lines the list shows (D9): Needs review → On, watermark now (A8), or back to
  /// the pause it replaced (R20).
  public func approveChanges(_ key: PlaybookKey) async throws {
    let definition = try runnable(key)
    let (hash, written) = (definition.spendLinesHash, definition.unresolvedSpendLinesHash)
    try await changeRecord(key) { record, now in record.approving(now: now, spendHash: hash, unresolvedSpendHash: written) }
  }

  public func setPauseAll(_ isPaused: Bool) async throws {
    try await changeStates { states, now in states.settingPauseAll(isPaused, now: now) }
  }

  /// Move Aside and Start Fresh (A15): every playbook then reads Off.
  public func moveStateAside() async throws {
    guard let lock = await acquireLock() else { throw PlaybookServiceError.schedulerElsewhere }
    do {
      try stateStore.moveAside(holding: lock, now: dependencies.clock(), timeZone: dependencies.timeZone)
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
    await scanNow()
  }

  private func changeRecord(
    _ key: PlaybookKey, _ change: @escaping @Sendable (PlaybookRecord, Date) -> PlaybookRecord
  ) async throws {
    try await changeStates { states, now in
      states.setting(change(states.record(for: key) ?? .discovered, now), for: key)
    }
  }

  private func changeStates(_ change: @escaping @Sendable (PlaybookStates, Date) -> PlaybookStates) async throws {
    guard let lock = await acquireLock() else { throw PlaybookServiceError.schedulerElsewhere }
    let now = dependencies.clock()
    do {
      try stateStore.update(holding: lock) { change($0, now) }
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
    await refreshPlan(now: now)
    await rebuildNow()
  }

  // MARK: Runs

  /// Newest first, skipped slots included.
  public func runs(of key: PlaybookKey) async -> [PlaybookRunRecord] {
    let store = runStore
    return await Task.detached(priority: .userInitiated) { store.runs(of: key).records }.value
  }

  public func runDetail(_ key: PlaybookKey, runID: String) async throws -> PlaybookRunDetailFacts? {
    let store = runStore
    do {
      return try await Task.detached(priority: .userInitiated) {
        try PlaybookEngine.detail(key, runID: runID, store: store)
      }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
  }

  nonisolated static func detail(_ key: PlaybookKey, runID: String, store: PlaybookRunStore) throws
    -> PlaybookRunDetailFacts?
  {
    guard let record = try store.record(for: key, runID: runID) else { return nil }
    let report = try store.contents(of: .report, for: key, runID: runID).map { String(decoding: $0, as: UTF8.self) }
    // Only a completed run with no breach recorded findings (a run that did not complete leaves the
    // ledger unchanged, §3.3).
    var findings: SavedRunFindings?
    if case .completed = record.outcome?.result, record.outcome?.isFenceBreach == false,
      let data = try store.contents(of: .findings, for: key, runID: runID)
    {
      findings = try? PlaybookJSON.decoder().decode(SavedRunFindings.self, from: data)
    }
    return PlaybookRunDetailFacts(
      record: record, report: report, findings: findings, folder: try store.runFolder(for: key, runID: runID))
  }

  /// The report was shown. Another Corc's window changes nothing (it holds no lock), silently.
  public func markRead(_ key: PlaybookKey, runID: String) async throws {
    guard let lock, lock.isHeld else { return }
    let store = runStore
    do {
      // A record read and written, under the store's write lock: off the main actor (review MED-2).
      _ = try await Task.detached(priority: .userInitiated) { try store.markRead(key, runID: runID, holding: lock) }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
    await rebuildNow()
  }

  // MARK: Starters (O9)

  /// Throws when the starters bundle is missing from the app. Read off the main actor.
  public func starterOptions(for project: URL) async throws -> [StarterPlaybookOption] {
    let starters = dependencies.starters
    do {
      return try await Task.detached(priority: .userInitiated) {
        try StarterPlaybookWriter.options(for: project, starters: try starters())
      }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
  }

  /// Writes only folders that are not there; never overwrites. Off the main actor; rescans after.
  public func addStarters(_ ids: [String], to project: URL) async throws -> [URL] {
    let starters = dependencies.starters
    let added: [URL]
    do {
      added = try await Task.detached(priority: .userInitiated) {
        try StarterPlaybookWriter.add(ids, starters: try starters(), to: project)
      }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
    await scanNow()
    return added
  }

  // MARK: Own copies (O7)

  /// Throws when a run record that may name a copy can't be read.
  public func heldCopies() async throws -> [HeldPlaybookCopy] {
    let store = runStore
    let state = stateStore
    let holder = lock?.isHeld == true ? lock : nil
    do {
      return try await Task.detached(priority: .userInitiated) {
        try PlaybookHeldCopies.read(from: store, state: state.read(), rebuildingWith: holder)
      }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
  }

  /// Why this Corc can't record a playbook copy's removal now; nil when it can. Only the
  /// scheduler lock holder writes run records (A7), and the holder keeps the lock for its whole life
  /// (a takeover here is the one every tick tries). The Worktrees sheet asks BEFORE it removes a
  /// playbook's copy (review L7): removed first and then refused, the run would say it kept a copy
  /// that is gone. Each cause is its own (review LOW-3).
  public func copyRemovalBlocker() async -> PlaybookCopyRemovalBlocker? {
    if await acquireLock() != nil { return nil }
    if isQuitting { return .quitting }
    if let lockError { return .lockFailed(lockError) }
    return .schedulerElsewhere
  }

  /// The Worktrees sheet removed the kept copy at `path`: its run records say so.
  public func markCopyRemoved(at path: String) async throws {
    guard let lock = await acquireLock() else { throw PlaybookServiceError.schedulerElsewhere }
    let store = runStore
    do {
      // Run records are read (every one when the held-runs index can't be trusted): off the main actor.
      _ = try await Task.detached(priority: .userInitiated) { try store.markCopyRemoved(at: path, holding: lock) }.value
    } catch {
      throw PlaybookServiceError.wrapping(error)
    }
    await rebuildNow()
  }
}
