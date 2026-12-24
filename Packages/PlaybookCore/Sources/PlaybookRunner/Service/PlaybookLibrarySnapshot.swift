import Foundation
import PlaybookCore

/// One playbook's row (plan §3.11), as the app's `PlaybookRow` shows it.
public struct PlaybookRowSnapshot: Equatable, Sendable {
  public let key: PlaybookKey
  public let fileURL: URL
  /// nil when Invalid or Missing.
  public let definition: PlaybookDefinition?
  /// Why it is Invalid; nil otherwise.
  public let problem: String?
  public let record: PlaybookRecord
  /// Running for this Corc's run in flight from the moment it starts getting ready, before it
  /// marks itself running in `state.json` (QA pass 3 B1); else from the record.
  public let chip: PlaybookChip
  /// A run waits in this Corc's queue behind another one (one run at a time, A7): Stop drops it.
  public let isQueued: Bool
  /// When the run in flight started (this Corc's: when it started getting ready); nil when idle.
  public let runningSince: Date?
  /// nil when no scheduled run will come (manual, not On, Pause All, another Corc schedules, a
  /// project limit).
  public let nextRun: Date?
  /// The newest run, a skipped slot included.
  public let lastRun: PlaybookRunRecord?
}

/// One recent project's playbooks.
public struct PlaybookProjectSnapshot: Equatable, Sendable {
  /// The scan's canonical folder.
  public let folder: URL
  /// The recent as the app opened it (`ProjectContext.url`): the app finds its project by this, with
  /// no file system call on the main actor.
  public let openedFolder: URL
  public let place: ScannedProjectPlace
  /// Why its `.commandos/playbooks` folder can't be read.
  public let unreadable: String?
  public let rows: [PlaybookRowSnapshot]
}

/// What the Playbooks window lists and the toolbar dot reads (the app maps it to `PlaybookLibrary`).
public struct PlaybookLibrarySnapshot: Equatable, Sendable {
  public let projects: [PlaybookProjectSnapshot]
  public let isPauseAll: Bool
  public let isSchedulerElsewhere: Bool
  public let isUsageOn: Bool
  public let unreadableState: String?
  /// An unread run (D2: news or something wrong) or a self-paused playbook.
  public let hasUnread: Bool
  /// An unread run, not only a self-paused playbook: the toolbar button then says "new results"
  /// (`PlaybookToolbarText`, QA pass 5 B7).
  public let hasUnreadRun: Bool
  /// The run the toolbar's Playbooks button opens the window at: the newest unread run of every listed
  /// playbook, across every project (Chase 2026-10-01). With none, the newest self-pause — the run that
  /// paused a self-paused playbook, or its newest run when that one is not listed — so the window opens
  /// with that playbook selected (orchestrator, 2026-10-01). nil with neither: the window then shows
  /// what it showed last.
  public let toolbarRun: PlaybookRunRecord?
  public let lastScanned: Date?

  public static let empty = PlaybookLibrarySnapshot(
    projects: [], isPauseAll: false, isSchedulerElsewhere: false, isUsageOn: false, unreadableState: nil,
    hasUnread: false, hasUnreadRun: false, toolbarRun: nil, lastScanned: nil)
}

/// Builds the snapshot from a scan, the state and the run records. Pure.
public enum PlaybookLibraryBuilder {
  public struct Input: Sendable {
    public let scan: PlaybookLibraryScan
    public let state: PlaybookStateReading
    /// Each listed playbook's runs, newest first: at least its newest run and every run in flight,
    /// holding a copy or unread (`PlaybookRunStore.libraryRuns`) — all a row needs.
    public let runs: [PlaybookKey: [PlaybookRunRecord]]
    public let queued: Set<PlaybookKey>
    /// This process's run in flight and when it started.
    public let inFlight: (key: PlaybookKey, since: Date)?
    public let nextRuns: [PlaybookKey: Date]
    /// Each scanned folder (canonical path) as the recents opened it.
    public let openedFolders: [String: URL]
    public let isSchedulerElsewhere: Bool
    public let isUsageOn: Bool
    public let lastScanned: Date?
  }

  public static func build(_ input: Input) -> PlaybookLibrarySnapshot {
    let states = input.state.states ?? .empty
    var hasUnread = false
    var hasUnreadRun = false
    var newestUnreadRun: PlaybookRunRecord?
    var newestSelfPause: PlaybookRunRecord?
    let projects = input.scan.projects.map { project -> PlaybookProjectSnapshot in
      let isScheduled = isSchedulable(project) && !input.isSchedulerElsewhere
      let rows = rowsAndFiles(of: project, states: states).map { key, fileURL, result in
        let record = states.record(for: key) ?? .discovered
        let runs = input.runs[key] ?? []
        if project.place.isListed {
          // A self-pause counts while a Needs review holds it too (review L1).
          let isSelfPaused = record.selfPauseReason != nil
          if runs.contains(where: \.isUnread) { hasUnreadRun = true }
          if isSelfPaused || hasUnreadRun { hasUnread = true }
          newestUnreadRun = newest(runs.filter(\.isUnread) + [newestUnreadRun].compactMap { $0 })
          // Runs are newest first: the first that paused it is its latest pause.
          if isSelfPaused, let pause = runs.first(where: \.pausedItself) ?? runs.first {
            newestSelfPause = newest([pause] + [newestSelfPause].compactMap { $0 })
          }
        }
        return row(
          key: key, fileURL: fileURL, result: result, record: record, runs: runs, input: input,
          isScheduled: isScheduled)
      }
      return PlaybookProjectSnapshot(
        folder: project.folder, openedFolder: input.openedFolders[project.folder.path] ?? project.folder,
        place: project.place, unreadable: project.unreadable, rows: rows)
    }
    let unreadable: String? =
      if case .unreadable(let reason) = input.state { PlaybookStoreError.unreadableState(reason).description } else { nil }
    return PlaybookLibrarySnapshot(
      projects: projects, isPauseAll: states.isPauseAll, isSchedulerElsewhere: input.isSchedulerElsewhere,
      isUsageOn: input.isUsageOn, unreadableState: unreadable, hasUnread: hasUnread, hasUnreadRun: hasUnreadRun,
      toolbarRun: newestUnreadRun ?? newestSelfPause, lastScanned: input.lastScanned)
  }

  /// In the run store's newest-first order: started, then run id (a tie keeps one answer).
  static func newest(_ runs: [PlaybookRunRecord]) -> PlaybookRunRecord? {
    runs.max { ($0.startedAt, $0.runID) < ($1.startedAt, $1.runID) }
  }

  /// The playbooks a tick may run: valid ones of listed projects whose folder reads (§3.1).
  public static func schedulable(_ scan: PlaybookLibraryScan) -> [SchedulablePlaybook] {
    scan.projects.filter(isSchedulable).flatMap { project in
      project.playbooks.compactMap { playbook in
        guard case .valid(let definition) = playbook.result else { return nil }
        return SchedulablePlaybook(key: playbook.key, schedule: definition.schedule)
      }
    }
  }

  /// Every key a row shows: the run records to read for the snapshot.
  public static func rowKeys(_ scan: PlaybookLibraryScan, state: PlaybookStateReading) -> Set<PlaybookKey> {
    let states = state.states ?? .empty
    return Set(scan.projects.flatMap { rowsAndFiles(of: $0, states: states).map(\.0) })
  }

  static func isSchedulable(_ project: ScannedProject) -> Bool {
    project.place.isListed && project.unreadable == nil
  }

  /// What a row's folder holds: a scanned playbook, or — for a project whose state the scan keeps —
  /// a playbook `state.json` still lists whose folder is gone (Missing, so it stays visible).
  enum RowSource: Equatable {
    case scanned(ScannedPlaybook.Result)
    case gone
  }

  private static func rowsAndFiles(of project: ScannedProject, states: PlaybookStates)
    -> [(PlaybookKey, URL, RowSource)]
  {
    let scanned = project.playbooks.map { ($0.key, $0.fileURL, RowSource.scanned($0.result)) }
    guard let base = project.recordedBase else { return scanned }
    let seen = Set(project.playbooks.map(\.key))
    let gone = states.entries.filter { entry in
      entry.key.repository == base.repository && entry.key.projectSubpath == base.projectSubpath
        && !seen.contains(entry.key)
    }.map { entry in
      let file = project.folder.appendingPathComponent(PlaybookFolderReader.playbooksPath, isDirectory: true)
        .appendingPathComponent(entry.key.id, isDirectory: true).appendingPathComponent(PlaybookParser.fileName)
      return (entry.key, file, RowSource.gone)
    }
    return scanned + gone
  }

  private static func row(
    key: PlaybookKey, fileURL: URL, result: RowSource, record: PlaybookRecord, runs: [PlaybookRunRecord],
    input: Input, isScheduled: Bool
  ) -> PlaybookRowSnapshot {
    let definition: PlaybookDefinition?
    let problem: String?
    let scan: PlaybookScan
    switch result {
    case .scanned(.valid(let parsed)):
      definition = parsed
      problem = nil
      scan = .valid(spendLinesHash: parsed.spendLinesHash)
    case .scanned(.invalid(let reason)):
      definition = nil
      problem = reason
      scan = .invalid
    case .gone:
      definition = nil
      problem = nil
      scan = .missing
    }
    // This Corc's run in flight is running while it gets ready too: it is not waiting behind
    // another run, and Stop ends it.
    let inFlightSince = input.inFlight.flatMap { $0.key == key ? $0.since : nil }
    let runningSince: Date? =
      inFlightSince ?? record.runningRunID.flatMap { runID in runs.first { $0.runID == runID }?.startedAt }
    // An unreadable `state.json` leaves the mode unknown: Unknown, not the Off of a missing record (QA11).
    let known = input.state.states == nil ? nil : record
    return PlaybookRowSnapshot(
      key: key, fileURL: fileURL, definition: definition, problem: problem, record: record,
      chip: inFlightSince != nil ? .running : PlaybookChip(record: known, scan: scan, provider: definition?.provider),
      isQueued: input.queued.contains(key), runningSince: runningSince,
      nextRun: isScheduled ? input.nextRuns[key] : nil, lastRun: runs.first)
  }
}

extension ScannedProjectPlace {
  /// Scheduled from here: not a copy of a listed repository, not outside git, a kind WorktreeCore copies.
  var isListed: Bool {
    if case .listed = self { return true }
    return false
  }
}
