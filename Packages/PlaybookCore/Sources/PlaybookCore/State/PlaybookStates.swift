import Foundation
import SessionAllocation

/// Which playbook a record belongs to (plan §3.1): the repository's main worktree plus the project's
/// subfolder in it, plus the playbook id. A linked worktree of a listed repo is never its own key.
public struct PlaybookKey: Codable, Hashable, Comparable, Sendable {
  /// The canonical path of the repository's main worktree.
  public let repository: String
  /// The project folder inside the repository; "" when the project is the repository root.
  public let projectSubpath: String
  public let id: String

  public init(repository: String, projectSubpath: String, id: String) {
    self.repository = repository
    self.projectSubpath = projectSubpath
    self.id = id
  }

  public static func < (lhs: PlaybookKey, rhs: PlaybookKey) -> Bool {
    (lhs.repository, lhs.projectSubpath, lhs.id) < (rhs.repository, rhs.projectSubpath, rhs.id)
  }
}

/// Everything in `state.json` (plan §3.1): every playbook's record, plus Pause All. `PlaybookRunner`'s
/// store reads and writes it under the scheduler lock (A7); this is the model only. Every change
/// returns a new value.
public struct PlaybookStates: Codable, Equatable, Sendable {
  public static let currentSchemaVersion = 1

  public struct Entry: Codable, Equatable, Sendable {
    public let key: PlaybookKey
    public let record: PlaybookRecord

    public init(key: PlaybookKey, record: PlaybookRecord) {
      self.key = key
      self.record = record
    }
  }

  public let schemaVersion: Int
  /// Pause All Schedules: no scheduled run starts; Run Now still works.
  public let isPauseAll: Bool
  /// Sorted by key, so the file is stable.
  public let entries: [Entry]

  public init(isPauseAll: Bool = false, entries: [Entry] = []) {
    schemaVersion = Self.currentSchemaVersion
    self.isPauseAll = isPauseAll
    self.entries = entries.sorted { $0.key < $1.key }
  }

  public static let empty = PlaybookStates()

  public func record(for key: PlaybookKey) -> PlaybookRecord? {
    entries.first { $0.key == key }?.record
  }

  public func setting(_ record: PlaybookRecord, for key: PlaybookKey) -> PlaybookStates {
    PlaybookStates(
      isPauseAll: isPauseAll, entries: entries.filter { $0.key != key } + [Entry(key: key, record: record)])
  }

  /// Pause All on or off. Off sets every On playbook's watermark to now (A8), so the slots that
  /// passed while paused do not run at once. Setting the value it already has changes nothing: a
  /// repeated Off must not drop a pending catch-up.
  public func settingPauseAll(_ isPaused: Bool, now: Date) -> PlaybookStates {
    guard isPaused != isPauseAll else { return self }
    let resumed = isPaused ? entries : entries.map { entry in
      entry.record.mode == .on ? Entry(key: entry.key, record: entry.record.settingWatermark(to: now)) : entry
    }
    return PlaybookStates(isPauseAll: isPaused, entries: resumed)
  }

  /// Scheduled runs started on `dayKey`, across every playbook (the D8 daily cap).
  public func scheduledRuns(onDay dayKey: String) -> Int {
    entries.reduce(0) { $0 + $1.record.scheduledRuns(onDay: dayKey) }
  }

  /// The playbook marked running, if any: one run at a time (A7).
  public var runningKey: PlaybookKey? {
    entries.first { $0.record.runningRunID != nil }?.key
  }
}

/// What a playbook's row shows (plan §3.11): On · Paused · Off · Needs review · Invalid · Missing ·
/// Codex off · Running, and Unknown while `state.json` can't be read.
public enum PlaybookChip: Equatable, Sendable {
  case running
  case missing
  case invalid
  case codexOff
  case needsReview
  case paused(PauseReason)
  case on
  case off
  /// `state.json` can't be read, so whether it is On is unknown (QA11): not Off, which it may not be.
  case unknown

  /// Running first, then what stops the playbook from running, then its mode. A nil `record`:
  /// `state.json` can't be read, so the mode is unknown.
  public init(record: PlaybookRecord?, scan: PlaybookScan, provider: Provider?, isCodexAllowed: Bool = PlaybookTunables.isCodexAllowed) {
    if record?.runningRunID != nil {
      self = .running
    } else if record?.isMissing == true || scan == .missing {
      self = .missing
    } else if scan == .invalid {
      self = .invalid
    } else if provider == .codex, !isCodexAllowed {
      self = .codexOff
    } else if let record {
      switch record.mode {
      case .off: self = .off
      case .on: self = .on
      case .paused(let reason): self = .paused(reason)
      case .needsReview: self = .needsReview
      }
    } else {
      self = .unknown
    }
  }
}
