import Foundation
import PlaybookCore
import WorktreeCore

/// A copy a playbook run holds or kept (plan §3.3 step 5, O7, O10): running or half made (locked or
/// about to be), or kept after the run (a fence breach, a failed removal).
public struct HeldPlaybookCopy: Equatable, Sendable {
  public let record: PlaybookRunRecord
  public let copy: PlaybookRunCopy
  /// Its run is in flight per the shared `state.json` — whichever Corc started it.
  public let isRunning: Bool

  /// Its owner counts as a running agent, so the copy is never removable (review P2): the run is in
  /// flight, or its record says the run hasn't released the copy — being made (recorded before
  /// `git worktree add`, locked only after it) or in use, or left so by a crash until the launch sweep.
  /// The record decides, whatever `state.json` says.
  public var isInUse: Bool { isRunning || copy.status.isUnreleased }
}

/// Every held copy, from the run records of EVERY project in the data folder (not only the recent
/// projects'), so a kept copy of a project dropped from recents never reads as a lost copy. Only the
/// records that may hold one are read (`PlaybookRunStore.runsThatMayHoldCopies`, review L5).
public enum PlaybookHeldCopies {
  /// Throws when a run record that may name a copy can't be read: the Worktrees sheet then proves
  /// nothing is its own (`RecordedCopies.unreadable`). A run folder with no `run.json` names no copy
  /// (a run saves its record before it makes one), so it is not a reason to throw.
  /// `rebuildingWith`: the scheduler lock this process holds, if any (`runsThatMayHoldCopies`).
  public static func read(
    from store: PlaybookRunStore, state: PlaybookStateReading, rebuildingWith lock: SchedulerLockHandle? = nil
  ) throws -> [HeldPlaybookCopy] {
    let listing = store.runsThatMayHoldCopies(rebuildingWith: lock)
    // A folder of runs that can't be listed may hold a kept copy's record (review MED-1).
    if let unlisted = listing.unlisted.first {
      throw PlaybookStoreError.unreadableRun("\(unlisted.folder.lastPathComponent): \(unlisted.reason)")
    }
    if let unreadable = listing.unreadable.first(where: { HeldRunIndex.hasRecordFile($0.folder) }) {
      throw PlaybookStoreError.unreadableRun("\(unreadable.folder.lastPathComponent): \(unreadable.reason)")
    }
    return listing.records.compactMap { record in
      guard let copy = record.copy, copy.status.isHeld else { return nil }
      return HeldPlaybookCopy(record: record, copy: copy, isRunning: isRunning(record, state: state))
    }
  }

  /// `state.json` names the run in flight. When it can't be read, a record with no outcome counts as
  /// running: its lock then blocks removal, the safe side.
  static func isRunning(_ record: PlaybookRunRecord, state: PlaybookStateReading) -> Bool {
    guard let states = state.states else { return record.isRunning }
    return states.record(for: record.playbook)?.runningRunID == record.runID
  }
}

/// What the Worktrees sheet decides ownership with, once the playbook copies join the saved agent
/// sessions' copies (plan PB3 #7, O7).
public struct PlaybookCopyOwnership: Equatable, Sendable {
  public let recorded: RecordedCopy
  public let ownerID: UUID
  /// `ProjectContext.id` of the project the playbook belongs to.
  public let projectID: String
  /// `HeldPlaybookCopy.isInUse`: its owner joins the live agent ids.
  public let isInUse: Bool

  public init(recorded: RecordedCopy, ownerID: UUID, projectID: String, isInUse: Bool) {
    self.recorded = recorded
    self.ownerID = ownerID
    self.projectID = projectID
    self.isInUse = isInUse
  }

  /// `recorded`, owned by `ownerID` alone and marked a playbook run's (review P1): the sheet's confirm
  /// then says the run's report stays, not that a conversation can't be relaunched. The owner id — the
  /// one the copy's lock names — replaces whatever ids `recorded` carries (review L5b), so the lock, the
  /// live ids and the running-agent blocker always name the same agent.
  var recordedAsPlaybookRun: RecordedCopy {
    RecordedCopy(
      path: recorded.path, branch: recorded.branch, baseCommit: recorded.baseCommit, baseBranch: recorded.baseBranch,
      agentIDs: [ownerID], playbookOwnerIDs: [ownerID])
  }
}

public struct JoinedCopyOwnership: Equatable, Sendable {
  public let recorded: RecordedCopies
  /// The project's saved sessions plus its playbook copies' owners: their copies count and list as
  /// the project's.
  public let projectAgentIDs: Set<UUID>
  /// The live agent panes plus every in-use playbook copy's owner (`HeldPlaybookCopy.isInUse`): its
  /// lock is then live, never stale — and before the copy is locked its running owner blocks on its
  /// own (P2) — so the sheet and `WorktreeRemover` refuse to remove it.
  public let liveAgentIDs: Set<UUID>
  /// Every playbook copy's owner: a removed copy whose agent ids include one marks its run record,
  /// not the saved sessions.
  public let playbookOwnerIDs: Set<UUID>

  /// A playbook run's copy: one of the copy's agent ids is a playbook copy's owner.
  public func isPlaybookCopy(agentIDs: [UUID]) -> Bool {
    agentIDs.contains { playbookOwnerIDs.contains($0) }
  }

  /// What blocks the Worktrees sheet from removing the copy these agent ids own, BEFORE it removes
  /// anything (review L7): a playbook run's copy while this Corc can't mark it removed
  /// (`PlaybookEngine.copyRemovalBlocker`). Removed first and then refused, the run would say it kept
  /// a copy that is gone. nil: the removal may go ahead.
  public func removalBlocker(agentIDs: [UUID], recording blocker: PlaybookCopyRemovalBlocker?)
    -> PlaybookCopyRemovalBlocker?
  {
    isPlaybookCopy(agentIDs: agentIDs) ? blocker : nil
  }

  /// `savedEntries` / `playbookCopies` nil: that source can't be read, so nothing is owned.
  public static func join(
    savedEntries: [RecordedCopy]?, savedProjectAgentIDs: Set<UUID>, liveAgentIDs: Set<UUID>,
    playbookCopies: [PlaybookCopyOwnership]?, projectID: String
  ) -> JoinedCopyOwnership {
    let copies = playbookCopies ?? []
    let recorded: RecordedCopies =
      if let savedEntries, let playbookCopies {
        .grouping(savedEntries + playbookCopies.map(\.recordedAsPlaybookRun))
      } else {
        .unreadable
      }
    return JoinedCopyOwnership(
      recorded: recorded,
      projectAgentIDs: savedProjectAgentIDs.union(copies.filter { $0.projectID == projectID }.map(\.ownerID)),
      liveAgentIDs: liveAgentIDs.union(copies.filter(\.isInUse).map(\.ownerID)),
      playbookOwnerIDs: Set(copies.map(\.ownerID)))
  }
}
