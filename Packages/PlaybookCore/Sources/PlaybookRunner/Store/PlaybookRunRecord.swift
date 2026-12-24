import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// Why a run was asked to stop before it ended on its own (plan §3.3: `stopped` is tracked apart from
/// `timedOut`).
public enum PlaybookStopReason: String, Codable, Sendable {
  /// Stop in the Playbooks window.
  case byOwner
  /// A scheduled run's account reached the mid-run usage stop line (A9).
  case forUsage
  /// Corc quit.
  case quit

  public var result: PlaybookRunResult { self == .forUsage ? .stoppedForUsage : .stopped }
}

/// Where a run's own copy is in its life (plan §3.3 steps 5 and 11, O10).
public enum PlaybookCopyStatus: Codable, Equatable, Sendable {
  /// Recorded before `git worktree add` runs, so a copy being made — or one a crash left half made —
  /// is never a lost copy.
  case making
  /// Made and locked under the run's owner id.
  case inUse
  /// Removed with its branch after the run.
  case removed
  /// Kept on purpose: a fence breach, a failed removal, a copy not clean after it was made.
  case kept(reason: String)
  /// A kept copy removed later: from the Worktrees sheet, or found gone by a launch sweep (review L7).
  case removedLater

  /// The copy may still be on disk as this run's: running, half made, or kept.
  public var isHeld: Bool {
    switch self {
    case .making, .inUse, .kept: true
    case .removed, .removedLater: false
    }
  }

  /// The run hasn't released the copy yet: being made or in use (or left so by a crash until the
  /// launch sweep). Never removable from the Worktrees sheet (review P2).
  public var isUnreleased: Bool {
    switch self {
    case .making, .inUse: true
    case .removed, .kept, .removedLater: false
    }
  }
}

/// A run's own copy of the repository, as `run.json` records it.
public struct PlaybookRunCopy: Codable, Equatable, Sendable {
  /// The id the copy is locked under (`WorktreeLocker.reason(agentID:)`): one UUID per run (O10).
  public let ownerID: UUID
  public let worktree: CreatedWorktree
  public internal(set) var status: PlaybookCopyStatus
  /// The copy right after it was made: what the fence check compares against, also at the launch
  /// sweep after a crash. nil until the baseline step.
  public internal(set) var baseline: CopySnapshot?

  public init(ownerID: UUID, worktree: CreatedWorktree, status: PlaybookCopyStatus, baseline: CopySnapshot? = nil) {
    self.ownerID = ownerID
    self.worktree = worktree
    self.status = status
    self.baseline = baseline
  }

  public var keptReason: String? {
    if case .kept(let reason) = status { return reason }
    return nil
  }
}

/// One run's `run.json` (plan §3.1, §3.3, O10): written when the run is made, again at every step
/// that matters after a crash (the copy before it exists, the process at spawn), and last with the
/// outcome. A skipped slot is a run record too. Fields change only inside this module; a reader gets
/// a value.
public struct PlaybookRunRecord: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public let schemaVersion: Int
  /// The run folder's name: `<yyyy-MM-dd-HHmmss>-<4 characters>`.
  public let runID: String
  public let playbook: PlaybookKey
  /// The playbook's name when the run read it; nil when it could not be read.
  public internal(set) var playbookName: String?
  /// The project folder as opened (`ProjectContext.url.path`).
  public let projectFolder: String
  public let trigger: RunTrigger
  /// The slot a scheduled run took; nil for Run Now.
  public let slot: Date?
  public let startedAt: Date
  public internal(set) var endedAt: Date?
  /// nil while the run is in flight.
  public internal(set) var outcome: PlaybookRunOutcome?
  public internal(set) var account: Subscription?
  public internal(set) var model: String?
  /// What the CLI printed for `--version`.
  public internal(set) var cliVersion: String?
  /// The commit audited (the copy's base, D6).
  public internal(set) var commit: String?
  public internal(set) var copy: PlaybookRunCopy?
  /// The audit CLI, saved the moment it starts (A5): the launch sweep checks pid + start time before
  /// any kill.
  public internal(set) var process: ProcessStartIdentity?
  /// The CLI's environment tag, saved before it runs, and the descendants recorded as they appear
  /// (PP3, A4): what the launch sweep looks for past the CLI and its group. nil before the CLI's
  /// launch, and in records older than PP3.
  public internal(set) var processTree: RunProcessTree?
  /// Set when Stop, the usage stop or quit asked the run to end.
  public internal(set) var stopRequest: PlaybookStopReason?
  /// Tool calls the CLI refused (Claude's `permission_denials`), by tool name.
  public internal(set) var permissionDenials: [String]
  /// What the fence check found: changed files, a moved HEAD, a write to an audit-only store.
  public internal(set) var fenceProblems: [String]
  /// Notes about the findings (ids the agent misused, fields Corc ignored), and what the launch
  /// sweep could not look for after a crash (PP3).
  public internal(set) var warnings: [String]
  /// The run has news D2 notifies about, and its report has not been shown yet.
  public internal(set) var isUnread: Bool
  /// This run's end paused its playbook (failures in a row, or a fence breach).
  public internal(set) var pausedItself: Bool
  /// Step 12's two-phase commit: the outcome the run will have once its ledger is saved, and the
  /// SHA-256 of the exact ledger bytes it saves. Written BEFORE the ledger. After a crash, the launch
  /// sweep reads the ledger: the same digest → the ledger has this run's findings, so the run
  /// completed; anything else → the ledger is untouched, so the run was interrupted.
  public internal(set) var pendingOutcome: PlaybookRunOutcome?
  public internal(set) var pendingLedgerDigest: String?

  public init(
    runID: String, playbook: PlaybookKey, projectFolder: String, trigger: RunTrigger, slot: Date?, startedAt: Date
  ) {
    schemaVersion = Self.currentSchemaVersion
    self.runID = runID
    self.playbook = playbook
    self.projectFolder = projectFolder
    self.trigger = trigger
    self.slot = slot
    self.startedAt = startedAt
    playbookName = nil
    endedAt = nil
    outcome = nil
    account = nil
    model = nil
    cliVersion = nil
    commit = nil
    copy = nil
    process = nil
    processTree = nil
    stopRequest = nil
    permissionDenials = []
    fenceProblems = []
    warnings = []
    isUnread = false
    pausedItself = false
    pendingOutcome = nil
    pendingLedgerDigest = nil
  }

  public var isRunning: Bool { outcome == nil }

  /// What a fence breach's sentence may say about this run (QA pass 4 MED-1): whether the fence check
  /// passed, and what became of the copy.
  public var fenceFacts: PlaybookFenceFacts {
    let shown: PlaybookFenceFacts.Copy =
      switch copy?.status {
      case .kept: .kept
      case .removed: .removed
      case .removedLater: .removedLater
      case .making, .inUse, nil: .notOnRecord
      }
    return PlaybookFenceFacts(hasFenceProblems: !fenceProblems.isEmpty, copy: shown)
  }

  /// D2: a run is worth a notification (and stays unread until shown) when it found new or reopened
  /// findings, could not read its findings, broke the fence, failed (timed out, interrupted and a
  /// model not found included), stopped for usage, or paused its playbook. A quiet completed run, a
  /// stop by Chase and a skipped slot are not.
  public static func isNotable(_ outcome: PlaybookRunOutcome, pausedItself: Bool) -> Bool {
    if outcome.isFenceBreach || pausedItself { return true }
    switch outcome.result {
    case .completed(let counts): return counts.hasNews
    case .findingsUnreadable, .failed, .timedOut, .interrupted, .stoppedForUsage, .modelNotFound: return true
    case .stopped, .skipped: return false
    }
  }

  /// The record with its outcome: the run is over.
  func finished(_ outcome: PlaybookRunOutcome, at date: Date, pausedItself: Bool) -> PlaybookRunRecord {
    var record = self
    record.outcome = outcome
    record.endedAt = date
    record.pausedItself = pausedItself
    record.isUnread = Self.isNotable(outcome, pausedItself: pausedItself)
    return record
  }

  func withCopy(_ copy: PlaybookRunCopy?) -> PlaybookRunRecord {
    var record = self
    record.copy = copy
    return record
  }

  func withCopyStatus(_ status: PlaybookCopyStatus) -> PlaybookRunRecord {
    guard var copy else { return self }
    copy.status = status
    return withCopy(copy)
  }
}
