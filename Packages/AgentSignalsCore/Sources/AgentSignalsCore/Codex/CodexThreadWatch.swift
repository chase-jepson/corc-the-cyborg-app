import Foundation

/// What a Codex pane knows of the thread it follows, for the screen check (CT-122, review-cx9): whether
/// the session has had a second thread, and the thread's own name. A value with no file I/O: the reads that
/// fill it run on the pane's own queue, outside the monitor's lock (`CodexThreadFiles`, review-cx9 MUST-B),
/// and land here through `withHistory(of:hasSubAgent:)` and `withName(of:_:)`.
///
/// - A second thread: a `subAgentThread` record the pane tailed, or one in the records the followed rollout
///   held before the pane's tail began (a resumed or forked thread's earlier spawns). Until that history is
///   scanned, a sub-agent counts (fail closed). For the screen's label rule only a sub-agent of this launch counts (`hasSubAgentThisLaunch`, #89).
/// - The name: Codex 0.161.0 names each new thread from its first message (a hidden title turn,
///   `tui/src/app/thread_routing.rs:2211-2243`, `thread_title.rs`) and shows it, trimmed
///   (`chatwidget.rs:186-189`), as the status line's last item (`model-with-reasoning · current-dir ·
///   thread-name`, `chatwidget.rs:463`). It keeps names only in `<CODEX_HOME>/session_index.jsonl`
///   (`rollout/src/session_index.rs:33-71`). Nil until read, or when it can't be. A Corc pane with the tools has a name
///   when it runs with Corc's file (`-p`, CX2). With only `-c` server keys Codex sends no title request (0.164.0, CX1).
public struct CodexThreadWatch: Sendable, Equatable {
  /// What this generation's records say of its sub-agents: tailed, or in a scanned history. Nothing clears it at a new follow: a
  /// sub-agent of the conversation the pane left may still run. Its own file says when it ends, whichever rollout the pane follows.
  private var subAgents = CodexSubAgentLedger()
  /// What each sub-agent's own rollout says, and when that was read (`CodexThreadFiles`).
  private var subAgentFiles: [String: CodexSubAgentFileRead] = [:]
  private var subAgentFilesReadAt: Date?
  /// When this generation's CLI started: what its rollouts say from before is history (M3).
  private let launchedAt: Date
  /// The newest stamp of a sub-agent record this generation saw, tailed or in a scanned history. A record with no stamp, and a history Corc
  /// couldn't read, count as the newest there is (fail closed). A sub-agent's own file is left out: what it says came after a record of the parent's.
  private var newestSubAgentAt: Date?
  /// The followed rollout's earlier records aren't scanned yet.
  private var isHistoryPending = false
  /// The rollout the pane follows now.
  public private(set) var followedPath: String?
  /// Counts the pane's follows, so a read that answers for an earlier one — even of the same rollout —
  /// changes nothing.
  public private(set) var follow = 0
  public private(set) var threadName: String?
  /// The folder the followed rollout's own first `session_meta` names (`cwd`): what Codex's status line draws as its folder item (`current-dir`). Nil until that
  /// line is read, or when it names none. The owner's path: kept in memory for the screen check only, never logged, written or shown (round D).
  public private(set) var folder: String?
  /// When a known sub-agent's own file last changed, by this pane's clock (`CodexSubAgentDoubt`).
  public private(set) var lastSubAgentFileChangeAt: Date?

  public init(launchedAt: Date = .distantPast) {
    self.launchedAt = launchedAt
  }

  /// The session has had a sub-agent — or its history isn't scanned yet (fail closed).
  public var hasSubAgent: Bool { subAgents.hasAny || isHistoryPending }

  /// A sub-agent of this launch: a record from at or after `launchedAt`, or a history not scanned yet (fail closed). Only then does the screen's label
  /// rule hold (CT-140). A sub-agent from before is history: that process is gone, and a resumed Codex draws no label until its `/subagents` picker loads
  /// the old threads (0.166.0, live on the stand-in, `docs/evidence/codex-resumed-subagent-2026-11-05.md`).
  public var hasSubAgentThisLaunch: Bool {
    isHistoryPending || newestSubAgentAt.map { $0 >= launchedAt } == true
  }

  /// The pane follows a rollout, so a Relaunch finds a conversation. Codex writes none before a first turn (CX7b, R2); a resumed Codex opens its own at once.
  public var hasConversation: Bool { followedPath != nil }

  /// Whether a sub-agent may be running now (M3). An unscanned history can't say yet.
  public var subAgentLiveness: CodexSubAgentLiveness {
    isHistoryPending ? .checking : subAgents.liveness(launchedAt: launchedAt, files: subAgentFiles, readAt: subAgentFilesReadAt)
  }

  /// What a rotation would end with this session's process (CX8): its sub-agents known to run, and those Corc can't tell
  /// of. An unscanned history can't say yet: one Corc can't tell of.
  public var subAgentDependents: SessionDependents {
    isHistoryPending
      ? SessionDependents(unclearSubAgents: 1)
      : subAgents.dependents(launchedAt: launchedAt, files: subAgentFiles, readAt: subAgentFilesReadAt)
  }

  /// Every sub-agent this session had is positively V2 (`CodexSubAgentLedger.isEverySubAgentV2`), so a cut row may read as main again. An unscanned history can't say.
  public var isEverySubAgentV2: Bool {
    !isHistoryPending && subAgents.isEverySubAgentV2(files: subAgentFiles)
  }

  /// The sub-agents whose own rollouts to read.
  public var subAgentThreads: [CodexSubAgentRef] { subAgents.knownThreads }

  /// The pane now follows the rollout at `path`: its history is pending, its name and folder unknown.
  func following(_ path: String) -> CodexThreadWatch {
    var next = self
    next.followedPath = path
    next.follow += 1
    next.isHistoryPending = true
    next.threadName = nil
    next.folder = nil
    return next
  }

  /// The followed rollout's first line named `cwd` as the session's folder; an empty one is none.
  func withFolder(_ cwd: String?) -> CodexThreadWatch {
    var next = self
    next.folder = cwd?.isEmpty == false ? cwd : nil
    return next
  }

  /// A write's own read of follow `follow`'s name (round D): the name held stands when the read found the same; another, or none, leaves it unread until the next
  /// refresh (`withName(ofFollow:_:)`). So a write never trusts a name the session index no longer gives.
  func confirmingName(ofFollow follow: Int, _ name: String?) -> CodexThreadWatch {
    guard follow == self.follow else { return self }
    let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let held = threadName, trimmed == held else { return withName(ofFollow: follow, nil) }
    return self
  }

  /// The same, from a read of the first line of follow `follow`'s rollout (a resumed conversation's, older than the tail). An earlier follow's answer, or none,
  /// changes nothing.
  func withFolder(ofFollow follow: Int, _ cwd: String?) -> CodexThreadWatch {
    guard follow == self.follow, let cwd, !cwd.isEmpty else { return self }
    return withFolder(cwd)
  }

  func notingSubAgent(_ life: CodexSubAgentLife? = nil, at: Date? = nil) -> CodexThreadWatch {
    var next = self
    next.subAgents = subAgents.noting(life, at: at)
    next.newestSubAgentAt = Self.newer(newestSubAgentAt, at ?? .distantFuture)
    return next
  }

  private static func newer(_ one: Date?, _ other: Date?) -> Date? {
    [one, other].compactMap { $0 }.max()
  }

  /// Typing is off for this pane: nothing reads the sub-agents' files, so what they said no longer stands. Unread holds until a look or a write's drain reads them again.
  func forgettingSubAgentFiles() -> CodexThreadWatch {
    guard !subAgentFiles.isEmpty || subAgentFilesReadAt != nil else { return self }
    var next = self
    next.subAgentFiles = [:]
    next.subAgentFilesReadAt = nil
    return next
  }

  /// A look at the sub-agents' own rollouts, read at `now`. A sub-agent named since it began stays unread, and holds.
  func withSubAgentFiles(_ report: CodexSubAgentFilesReport, at now: Date) -> CodexThreadWatch {
    var next = self
    next.subAgentFiles = report.reads
    next.subAgentFilesReadAt = now
    next.subAgents = subAgents.merged(with: report.nested)
    if report.hasChanged { next.lastSubAgentFileChangeAt = now }
    return next
  }

  /// The scan of the earlier records of follow `follow`'s rollout ended; one for an earlier follow changes
  /// nothing.
  func withHistory(ofFollow follow: Int, _ found: CodexSubAgentHistory) -> CodexThreadWatch {
    guard follow == self.follow, isHistoryPending else { return self }
    var next = self
    next.isHistoryPending = false
    next.subAgents = subAgents.merged(with: found.ledger)
    next.newestSubAgentAt = Self.newer(newestSubAgentAt, found.newestAt)
    return next
  }

  /// The same, from a ledger alone: with no stamps, any sub-agent in it may be this launch's.
  func withHistory(ofFollow follow: Int, subAgents found: CodexSubAgentLedger) -> CodexThreadWatch {
    withHistory(ofFollow: follow, CodexSubAgentHistory(ledger: found, newestAt: found.hasAny ? .distantFuture : nil))
  }

  /// The same, from a yes or no alone: a yes says nothing of its end.
  func withHistory(ofFollow follow: Int, hasSubAgent found: Bool) -> CodexThreadWatch {
    withHistory(ofFollow: follow, subAgents: found ? .unreadable : CodexSubAgentLedger())
  }

  /// The name Codex's session index gives the thread of follow `follow`, trimmed as Codex shows it; an empty
  /// one is none.
  func withName(ofFollow follow: Int, _ name: String?) -> CodexThreadWatch {
    guard follow == self.follow else { return self }
    var next = self
    let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
    next.threadName = trimmed?.isEmpty == false ? trimmed : nil
    return next
  }
}
