import AgentSignalsCore
import Foundation
import SessionAllocation

/// Finds the rollout a Codex pane's own process writes, and the next one whenever Codex switches threads
/// in that process (core-three I1b #1; review-pol2 LOW-3). The rollout appears at the thread's first
/// turn (C0: up to 611 s after the launch), and `/new`, `/clear`, `/resume`, `/fork` and `/cd` move the
/// TUI to another thread with its own file. The old thread's file stays open for writing at least 60 s
/// after the switch — Codex unloads a thread only when idle and unwatched that long — and sub-agents
/// write their own files from the same process (codex-cli 0.161.0 source, lane-cx4).
///
/// So a pane follows, among the rollouts its process tree holds open for writing, the top-level ones
/// only (`CodexConversationLocator.isResumable`: never an `exec` run or a sub-agent's thread):
/// - the one there is, when there is one;
/// - else the top-level rollout created last, of those created after the followed file — open beside
///   it, or after it closed: a thread started since (`/new`, `/clear`, `/fork`, `/cd`), the newest when
///   two started between looks (review-cx4 LOW-3). A thread resumed in place (`/resume`) has an older
///   file: the pane waits until the old thread's file closes;
/// - else it keeps what it follows. Two or more with nothing followed yet, two created at the same
///   moment, or a thread Codex opened only to read (`/resume` of one another Codex has open): it waits.
///   While it waits, the Enter that switched holds every write (no prompt record took it).
///
/// A file it switches to is read from the moment the finder last saw it not open — what the process
/// wrote since — and never from before the launch; a file it followed before, from where its reading
/// stopped (`AgentPaneSignals.followingCLIFile`). Each pane is looked at every `findInterval` until its
/// rollout is found, then every `switchInterval`; a look walks the process table once (a few
/// milliseconds), off the main thread, on the signals queue.
///
/// It also remembers, per pane, every rollout it saw open and when last (`seenOpen(pane:since:)`): the search
/// before Retry types a message again reads them all, since the attempt may be in a thread Codex closed
/// since (review-cx6). That record holds only while every rollout stays open a look gap: Codex closes an
/// idle thread's file `thread_unload_delay_secs` after it goes idle and unwatched — 60 s unless set, at
/// once for 0. So each look also reads the pane's account's `config.toml` and Corc's file beside it, the system's and
/// its managed one, and the `.codex/config.toml` layers of the folder the pane's CLI runs in — its process's own folder,
/// read from the kernel: Codex loads its config there at its start and never changes folder (`CodexThreadUnloadDelay`;
/// NOT read: `-c` flags, MDM or cloud layers; counted as unknown when MDM forces a
/// config), and a CLI whose delay read `maximumLookGap` or less, or unreadable, at any look leaves the record
/// unknown while it may have run (review-cx4, cx6 delta, lane-cx7).
public final class CodexRolloutFinder: @unchecked Sendable {
  public static let findInterval: TimeInterval = 2
  public static let switchInterval: TimeInterval = 4
  /// A look this long after the one before breaks the record of what was open: a rollout stays open at
  /// least its CLI's `thread_unload_delay_secs` (60 s unless set), so with a delay longer than this,
  /// one opened and closed between two looks this close is always seen.
  static let maximumLookGap: TimeInterval = 3 * switchInterval

  /// What this finder can say of the rollouts a pane's CLI held open since a time (`seenOpen(pane:since:)`).
  public enum SeenOpen: Sendable, Equatable {
    /// Every one, closed ones included, sorted.
    case known([String])
    /// It can't say: it did not watch the pane without a break since then, or let go of a rollout seen.
    case unwatched
    /// It can't say: a CLI that may have run since can close a rollout before a look sees it — its
    /// `thread_unload_delay_secs` is `maximumLookGap` or less, or can't be read.
    case mayCloseUnseen
  }
  /// The rollouts remembered per pane; past it the one seen longest ago goes, and with it every answer for
  /// a time it was seen after.
  static let seenLimit = 32

  /// One rollout a pane's process holds open for writing, as the choice reads it.
  struct OpenRollout: Sendable, Equatable {
    let path: String
    /// Its `session_meta`; nil while it can't be read.
    let meta: CodexSessionMeta?
    let createdAt: Date?
  }

  private struct PaneLook {
    var lastLookAt: Date?
    /// Each rollout open at the last look, with when it was last seen not open: the look before it
    /// showed (nil: open since the pane's first look, so the launch bounds it).
    var openSince: [String: Date?] = [:]
    var metas: [String: CodexSessionMeta] = [:]
    /// Every rollout seen open, with the last look that saw it.
    var seenOpen: [String: Date] = [:]
    /// Since when every look came within `maximumLookGap` of the one before.
    var unbrokenSince: Date?
    /// The newest last sight of a rollout let go past `seenLimit`.
    var forgottenSeenAt: Date?
    /// The pane's CLI at the last look, and whether any look since it started read its unload delay at
    /// `maximumLookGap` or less, or could not read it. Codex reads the delay once, at its start: a config
    /// changed since counts only when it is shorter (fail closed).
    var process: pid_t?
    var isUnloadDelayShort = false
    /// The last look at which the pane's CLI had such a delay.
    var shortDelaySeenAt: Date?
  }

  private let openRollouts: @Sendable (pid_t) -> [String]
  private let sessionMeta: @Sendable (String) -> CodexSessionMeta?
  private let creationDate: @Sendable (String) -> Date?
  private let clock: @Sendable () -> Date
  private let unloadDelaySeconds: @Sendable (Subscription, pid_t) -> UInt64?
  private let lock = NSLock()
  private var looks: [UUID: PaneLook] = [:]

  /// `codexHomes`: each account's CODEX_HOME, as its panes launch with it. `layerSkip`: what a Debug test-home run's
  /// project layers leave out (`CodexLayerSkip`).
  public convenience init(codexHomes: [Workspace: String], layerSkip: CodexLayerSkip = .none) {
    self.init(
      openRollouts: CodexConversationLocator.pathsOfOpenRollouts(heldBy:),
      sessionMeta: CodexConversationLocator.sessionMeta(atPath:), creationDate: AgentPaneSignals.fileCreationDate,
      clock: Date.init, unloadDelaySeconds: Self.unloadDelaySeconds(codexHomes: codexHomes, layerSkip: layerSkip))
  }

  /// `unloadDelaySeconds`: the `thread_unload_delay_secs` a pane's CLI, of its account and process, runs
  /// with; nil when it can't be read.
  init(
    openRollouts: @escaping @Sendable (pid_t) -> [String],
    sessionMeta: @escaping @Sendable (String) -> CodexSessionMeta?,
    creationDate: @escaping @Sendable (String) -> Date?, clock: @escaping @Sendable () -> Date,
    unloadDelaySeconds: @escaping @Sendable (Subscription, pid_t) -> UInt64?
  ) {
    self.openRollouts = openRollouts
    self.sessionMeta = sessionMeta
    self.creationDate = creationDate
    self.clock = clock
    self.unloadDelaySeconds = unloadDelaySeconds
  }

  /// The shortest of the delays each account's `config.toml`, Corc's file beside it, the system's config, its managed config and
  /// the project layers of the folder the CLI process runs in set (`CodexThreadUnloadDelay`); each of the
  /// four files is read once per look. nil for an account with no CODEX_HOME here, a process whose folder
  /// can't be read, a file any of them can't read, or MDM forcing `config_toml_base64` (`isForcedConfig`:
  /// that config is unseen and may set any delay or root marker; fail closed). The look runs on the
  /// signals queue, so `isForcedConfig` may read CFPreferences.
  static func unloadDelaySeconds(
    codexHomes: [Workspace: String], systemConfig: String = CodexThreadUnloadDelay.systemConfig,
    managedConfig: String = CodexThreadUnloadDelay.managedConfig,
    isForcedConfig: @escaping @Sendable () -> Bool = CodexThreadUnloadDelay.isForcedConfig,
    workingFolder: @escaping @Sendable (pid_t) -> String? = ProcessOpenFiles.workingFolder(pid:),
    layerSkip: CodexLayerSkip = .none
  ) -> @Sendable (Subscription, pid_t) -> UInt64? {
    { subscription, process in
      guard !isForcedConfig(), let home = codexHomes[subscription.workspace] else { return nil }
      let readings = (CodexThreadUnloadDelay.accountConfigs(codexHome: home) + [systemConfig, managedConfig])
        .map { CodexThreadUnloadDelay.reading(configAt: $0) }
      let seconds = readings.compactMap(\.seconds)
      guard seconds.count == readings.count, let folder = workingFolder(process),
        let project = CodexThreadUnloadDelay.projectSeconds(
          folder: folder, namesRootMarkers: readings.contains { $0.namesRootMarkers ?? true }, layerSkip: layerSkip)
      else { return nil }
      return min(seconds.min() ?? project, project)
    }
  }

  /// Looks at the process tree of `childPID` only while `isCurrent` still identifies this pane's
  /// launched, running CLI. The caller checks its saved kernel start time. Check again after the
  /// process listing and file reads: a reaped child can lose its pid during either one. No monitor
  /// lock is held during that check. A confirmed exit keeps the monitor on its existing rollout so
  /// its final bytes can drain; discovery cannot attach a new one after exit.
  public func look(_ monitor: AgentPaneMonitor, childPID: pid_t, isCurrent: @Sendable () -> Bool) {
    guard monitor.isCodex, childPID > 0, !monitor.hasConfirmedExit, isCurrent() else { return }
    let followed = monitor.cliFilePath
    // Taken before the listing: a file the listing does not show was opened after this moment, so what
    // it holds from before belongs to an earlier opening.
    let startedAt = clock()
    guard let previousLook = dueLook(monitor.paneID, followed: followed, at: startedAt) else { return }
    let paths = openRollouts(childPID)
    let delay = unloadDelaySeconds(monitor.configuration.subscription, childPID)
    let cachedMetas = lock.withLock { looks[monitor.paneID]?.metas ?? [:] }
    let open = paths.map { OpenRollout(path: $0, meta: cachedMetas[$0] ?? sessionMeta($0), createdAt: creationDate($0)) }
    guard !monitor.hasConfirmedExit, isCurrent() else { return }
    let since = lock.withLock {
      looks[monitor.paneID, default: PaneLook()].lastLookAt = startedAt
      noteSeen(paths, pane: monitor.paneID, at: startedAt, previousLook: previousLook.at)
      noteUnloadDelay(delay, pane: monitor.paneID, process: childPID, at: startedAt)
      let since = noteOpen(paths, pane: monitor.paneID, previousLook: previousLook.at)
      for candidate in open { if let meta = candidate.meta { looks[monitor.paneID]?.metas[candidate.path] = meta } }
      return since
    }
    let closedFollowedAt = followed.flatMap { paths.count > 1 && !paths.contains($0) ? creationDate($0) : nil }
    guard let path = Self.choice(followed: followed, open: open, followedCreatedAt: closedFollowedAt), path != followed
    else { return }
    guard !monitor.hasConfirmedExit, isCurrent() else { return }
    monitor.followCLIFile(path, recordsFrom: since[path] ?? nil)
  }

  /// The rollouts `pane`'s process tree held open for writing at any look since `since`, and at the looks
  /// up to `maximumLookGap` before it (one open then may have been open at `since`), closed ones included,
  /// sorted. Unknown when this finder can't say: a CLI that may have run since can close a rollout before a
  /// look sees it (`mayCloseUnseen`: its `thread_unload_delay_secs`, or one it can't read); it
  /// was not looking at the pane without a break from before `since` until now, or it let go of a rollout
  /// seen since, `seenLimit` (`unwatched`).
  public func seenOpen(pane: UUID, since: Date) -> SeenOpen {
    let now = clock()
    return lock.withLock {
      guard let look = looks[pane] else { return .unwatched }
      let from = since.addingTimeInterval(-Self.maximumLookGap)
      if let short = look.shortDelaySeenAt, short >= from { return .mayCloseUnseen }
      guard let unbroken = look.unbrokenSince, let last = look.lastLookAt, unbroken <= since,
        now.timeIntervalSince(last) <= Self.maximumLookGap
      else { return .unwatched }
      if let forgotten = look.forgottenSeenAt, forgotten >= from { return .unwatched }
      return .known(look.seenOpen.filter { $0.value >= from }.keys.sorted())
    }
  }

  /// Forgets every pane but `panes`.
  public func keep(_ panes: Set<UUID>) {
    lock.withLock { looks = looks.filter { panes.contains($0.key) } }
  }

  private struct PreviousLook {
    let at: Date?
  }

  /// The pane's look is due; its time is committed only after the candidates still belong to the
  /// launched process. A failed identity check cannot advance the seen-open watch.
  private func dueLook(_ pane: UUID, followed: String?, at now: Date) -> PreviousLook? {
    lock.withLock {
      let interval = followed == nil ? Self.findInterval : Self.switchInterval
      let last = looks[pane]?.lastLookAt
      if let last, now.timeIntervalSince(last) < interval { return nil }
      return PreviousLook(at: last)
    }
  }

  /// Notes the rollouts open at the look at `now`, after the one at `previousLook`. Lock held.
  private func noteSeen(_ paths: [String], pane: UUID, at now: Date, previousLook: Date?) {
    var look = looks[pane] ?? PaneLook()
    let isUnbroken = previousLook.map { now.timeIntervalSince($0) <= Self.maximumLookGap } ?? false
    if !isUnbroken || look.unbrokenSince == nil { look.unbrokenSince = now }
    for path in paths { look.seenOpen[path] = now }
    while look.seenOpen.count > Self.seenLimit, let oldest = look.seenOpen.min(by: { $0.value < $1.value }) {
      look.seenOpen[oldest.key] = nil
      look.forgottenSeenAt = max(look.forgottenSeenAt ?? oldest.value, oldest.value)
    }
    looks[pane] = look
  }

  /// Notes the unload delay read at the look at `now` for the pane's CLI `process` (nil: unreadable). A new
  /// process starts over. Lock held.
  private func noteUnloadDelay(_ seconds: UInt64?, pane: UUID, process: pid_t, at now: Date) {
    var look = looks[pane] ?? PaneLook()
    if look.process != process {
      look.process = process
      look.isUnloadDelayShort = false
    }
    let isShort = seconds.map { TimeInterval($0) <= Self.maximumLookGap } ?? true
    look.isUnloadDelayShort = look.isUnloadDelayShort || isShort
    if look.isUnloadDelayShort { look.shortDelaySeenAt = now }
    looks[pane] = look
  }

  /// The files open now, each with when it was last seen not open. Lock held.
  private func noteOpen(_ paths: [String], pane: UUID, previousLook: Date?) -> [String: Date?] {
    var look = looks[pane] ?? PaneLook()
    var since: [String: Date?] = [:]
    for path in paths { since[path] = look.openSince[path] ?? previousLook }
    look.openSince = since
    look.metas = look.metas.filter { since.keys.contains($0.key) }
    looks[pane] = look
    return since
  }

  /// The rollout to follow, from the ones open now (see the type's rules); nil: none yet.
  /// `followedCreatedAt`: when the followed file was created, if it is no longer open.
  static func choice(followed: String?, open: [OpenRollout], followedCreatedAt: Date? = nil) -> String? {
    let topLevel = open.filter { $0.meta.map(CodexConversationLocator.isResumable) ?? false }
    if topLevel.count == 1 { return topLevel[0].path }
    guard let followed else { return nil }
    let current = topLevel.first { $0.path == followed }
    guard let created = current.map(\.createdAt) ?? followedCreatedAt else { return followed }
    let newer = topLevel.filter { other in other.createdAt.map { $0 > created } ?? false }
    guard let newest = newer.compactMap(\.createdAt).max() else { return followed }
    let last = newer.filter { $0.createdAt == newest }
    return last.count == 1 ? last[0].path : followed
  }
}
