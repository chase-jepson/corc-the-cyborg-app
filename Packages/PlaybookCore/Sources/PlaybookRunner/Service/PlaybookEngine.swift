import CommandOSShell
import Foundation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// Scans the recents' playbook folders (`PlaybookLibraryScanner` in the app).
public protocol PlaybookLibraryScanning: Sendable {
  func scan(recents: [URL]) async -> PlaybookLibraryScan
}

extension PlaybookLibraryScanner: PlaybookLibraryScanning {}

/// The spend guard one run asks (plan §3.3 step 2).
public typealias PlaybookGuard = @Sendable (PlaybookDefinition, PlaybookStates) async -> GuardDecision

/// Builds one run's steps under the lock this process holds: `LivePlaybookRunSteps` in the app.
public typealias PlaybookStepsFactory =
  @MainActor (PlaybookRunRequest, SchedulerLockHandle, @escaping PlaybookGuard) -> any PlaybookRunSteps

/// What the engine reaches outside itself.
public struct PlaybookEngineDependencies {
  public let folder: PlaybookDataFolder
  public let scanner: any PlaybookLibraryScanning
  /// For the launch sweep (A5).
  public let copies: any PlaybookCopyHandling
  public let usage: any PlaybookUsageSource
  /// This Mac's accounts (`AgentToolchain.accounts`).
  public let accounts: [Subscription]
  public let makeSteps: PlaybookStepsFactory
  public let starters: @Sendable () throws -> [StarterPlaybook]
  public let clock: @Sendable () -> Date
  /// Seconds the Mac has been awake (`BoundedProcess.awakeUptime`): sleep between two ticks shows as
  /// wall time this clock did not see.
  public let awakeUptime: @Sendable () -> TimeInterval
  public let timeZone: TimeZone
  public let socketDirectory: String

  public init(
    folder: PlaybookDataFolder, scanner: any PlaybookLibraryScanning, copies: any PlaybookCopyHandling,
    usage: any PlaybookUsageSource, accounts: [Subscription], makeSteps: @escaping PlaybookStepsFactory,
    starters: @escaping @Sendable () throws -> [StarterPlaybook] = { try StarterPlaybooks.bundled() },
    clock: @escaping @Sendable () -> Date = Date.init,
    awakeUptime: @escaping @Sendable () -> TimeInterval = BoundedProcess.awakeUptime, timeZone: TimeZone = .current,
    socketDirectory: String = ClaudeSocketCleanup.socketDirectory
  ) {
    self.folder = folder
    self.scanner = scanner
    self.copies = copies
    self.usage = usage
    self.accounts = accounts
    self.makeSteps = makeSteps
    self.starters = starters
    self.clock = clock
    self.awakeUptime = awakeUptime
    self.timeZone = timeZone
    self.socketDirectory = socketDirectory
  }
}

/// Playbooks while Corc is open (plan §3.10, PB3): the scheduler lock and the launch sweep, the
/// library scan, one run at a time, the scheduler's ticks, the controls, the usage stop, quit.
///
/// Exactly once per slot rests on three things, all under the scheduler `flock` this process keeps
/// for its whole life (never released, so never while a run is in flight): only the lock holder
/// plans, sweeps or writes; a scheduled run takes its slot in one `state.json` write before anything
/// spends, and that write refuses a slot at or before the watermark (`PlaybookRun`); and a skip or a
/// missed slot moves the watermark too, so no slot is offered twice. A second Corc gets no lock:
/// it schedules, sweeps and changes nothing, and tries again each tick (it takes over, with a sweep
/// first, once the first one quits).
///
/// Main-actor state; the run pipeline, scans and record reads run off it.
@MainActor
public final class PlaybookEngine {
  /// What the window lists. Changes only on the main actor, then `onChange` runs.
  public private(set) var snapshot = PlaybookLibrarySnapshot.empty
  public var onChange: (@MainActor () -> Void)?
  /// A run ended with something D2 notifies about (also one the launch sweep ended).
  public var onNotice: (@MainActor (PlaybookNotice) -> Void)?

  let dependencies: PlaybookEngineDependencies
  private let recents: @MainActor () -> [URL]
  let scheduleClock: PlaybookScheduleClock
  private(set) var lock: SchedulerLockHandle?
  private var lockAttempt: Task<SchedulerLockHandle?, Never>?
  /// Why the last attempt to take the scheduler lock failed, when it failed with an error (not
  /// because another Corc holds it).
  private(set) var lockError: String?
  private(set) var scanned: PlaybookLibraryScan?
  /// The playbook files as the last scan found them: a tick scans again when they changed.
  private var scannedStamp: PlaybookFilesStamp?
  private var isLookingAtFiles = false
  /// Each scanned folder (canonical path) as the recents opened it: a run's project folder.
  private var openedFolders: [String: URL] = [:]
  private var lastScanned: Date?
  private var scanInFlight: Task<Void, Never>?
  private var isRescanWanted = false
  /// The last launch or wake: a slot before it was missed (D7).
  private(set) var watchingSince: Date
  /// When each schedulable playbook last became schedulable in this process (its project back in
  /// the scan, its folder readable again, a copy's repository listed): until then this Corc was
  /// not watching it, so a slot before it was missed, like one before a launch (D7, review MED-1).
  private var schedulableSince: [PlaybookKey: Date] = [:]
  /// The last tick's wall and awake times (sleep detection).
  private var lastTick: (wall: Date, awake: TimeInterval)?
  private var hasStarted = false
  private var isTicking = false
  var queue: [QueuedRun] = []
  private(set) var current: RunInFlight?
  private var nextRuns: [PlaybookKey: Date] = [:]
  private var rebuildTicket = 0
  private(set) var isQuitting = false
  private var quitStartedAt: TimeInterval?
  /// Plain notes for the log (a sweep that could not save, a run that never started).
  public private(set) var notes: [String] = []
  /// Each note as it is made: the app logs them, so no failure here is silent.
  public var onNote: (@MainActor (String) -> Void)?

  public init(dependencies: PlaybookEngineDependencies, recents: @escaping @MainActor () -> [URL]) {
    self.dependencies = dependencies
    self.recents = recents
    scheduleClock = PlaybookScheduleClock(timeZone: dependencies.timeZone)
    watchingSince = dependencies.clock()
  }

  var stateStore: PlaybookStateStore { PlaybookStateStore(folder: dependencies.folder) }
  var runStore: PlaybookRunStore { PlaybookRunStore(folder: dependencies.folder, timeZone: dependencies.timeZone) }

  // MARK: Launch

  /// Once, after launch: the launch sweep under the scheduler lock (A5, C2), a scan, a first tick.
  public func start() async {
    guard !hasStarted else { return }
    hasStarted = true
    watchingSince = dependencies.clock()
    lastTick = (watchingSince, dependencies.awakeUptime())
    await acquireLock()
    await scanNow()
    await tick()
  }

  /// The Mac woke: slots missed while it slept wait the catch-up delay (D7). Rescans and ticks.
  public func didWake() async {
    guard hasStarted, !isQuitting else { return }
    watchingSince = dependencies.clock()
    await scanNow()
    await tick()
  }

  /// One scheduler pass (every `PlaybookServiceTunables.tickInterval`): the usage stop of the run in
  /// flight, the lock (taken over when the holder quit), the 15-minute scan or a scan after a playbook
  /// file changed, due slots, the queue.
  public func tick() async {
    guard hasStarted, !isTicking, !isQuitting else { return }
    isTicking = true
    defer { isTicking = false }
    let now = dependencies.clock()
    let awake = dependencies.awakeUptime()
    if let lastTick, now.timeIntervalSince(lastTick.wall) - (awake - lastTick.awake) > PlaybookServiceTunables.sleepGap {
      watchingSince = now
    }
    lastTick = (now, awake)
    await checkMidRunUsage()
    let held = await acquireLock()
    let isScanDue = lastScanned.map { now.timeIntervalSince($0) >= PlaybookServiceTunables.scanInterval || now < $0 } ?? true
    if isScanDue {
      await scanNow()
    } else if scanInFlight == nil, await haveFilesChanged() {
      // An edit shows within a tick, and an On playbook whose spend lines changed turns Needs review
      // before its next slot (QA pass 3 B2).
      await scanNow()
    }
    if let held, let scanned { await schedule(now: now, lock: held, scan: scanned) }
    drain()
    await rebuildNow()
  }

  /// Takes the scheduler lock if this process does not hold it, sweeping first (C2). nil: another
  /// Corc holds it. One attempt at a time: two `flock`s from one process would refuse each other.
  @discardableResult
  func acquireLock() async -> SchedulerLockHandle? {
    if let lock, lock.isHeld { return lock }
    guard !isQuitting else { return nil }
    if let lockAttempt { return await lockAttempt.value }
    let attempt = Task { await sweepAndLock() }
    lockAttempt = attempt
    let handle = await attempt.value
    lockAttempt = nil
    return handle
  }

  private func sweepAndLock() async -> SchedulerLockHandle? {
    let outcome: LaunchSweep.Outcome
    do {
      outcome = try await LaunchSweep.runIfScheduler(
        folder: dependencies.folder, copies: dependencies.copies, now: dependencies.clock,
        socketDirectory: dependencies.socketDirectory)
    } catch {
      lockError = PlaybookRun.describe(error)
      note("The scheduler lock can't be taken: \(PlaybookRun.describe(error))")
      return nil
    }
    lockError = nil
    guard case .swept(let handle, let result) = outcome else { return nil }
    lock = handle
    result.notes.forEach(note)
    for record in result.endedRuns {
      if let notice = PlaybookNotice.make(for: record) { onNotice?(notice) }
    }
    return handle
  }

  // MARK: Scan

  /// Scans now; a request during a scan scans once more after it, so a change is never missed.
  public func scanNow() async {
    if let scanInFlight {
      isRescanWanted = true
      await scanInFlight.value
      return
    }
    let task = Task { await scanUntilQuiet() }
    scanInFlight = task
    await task.value
  }

  /// Scans when a playbook file changed since the last scan (`PlaybookFilesStamp`): the Playbooks
  /// window asks every few seconds while it is open, so a saved edit shows there within seconds.
  public func refreshIfFilesChanged() async {
    // One look or scan at a time (review-pbfix LOW-1): a stat or a git that hangs must not pile up a
    // waiting call per look, and a look during a scan would compare with the stamp before it and
    // queue a second scan.
    guard !isQuitting, !isLookingAtFiles, scanInFlight == nil else { return }
    isLookingAtFiles = true
    defer { isLookingAtFiles = false }
    if await haveFilesChanged() { await scanNow() }
  }

  /// The recents' playbook files differ from what the last scan read; true before the first scan.
  private func haveFilesChanged() async -> Bool {
    let opened = recents()
    let stamp = await Task.detached(priority: .utility) { PlaybookFilesStamp.take(recents: opened) }.value
    return stamp != scannedStamp
  }

  private func scanUntilQuiet() async {
    repeat {
      isRescanWanted = false
      await scanOnce()
    } while isRescanWanted
    scanInFlight = nil
  }

  private func scanOnce() async {
    let opened = recents()
    // Taken before the scan reads: a change made while it reads shows at the next look.
    let stamp = await Task.detached(priority: .utility) { PlaybookFilesStamp.take(recents: opened) }.value
    let scan = await dependencies.scanner.scan(recents: opened)
    // Off the main actor: resolving a recent's path stats it, and a stale network mount can block.
    openedFolders = await Task.detached(priority: .utility) {
      Dictionary(opened.map { (PathIdentity.canonical($0.path), $0) }) { first, _ in first }
    }.value
    scanned = scan
    scannedStamp = stamp
    let now = dependencies.clock()
    let schedulable = Set(PlaybookLibraryBuilder.schedulable(scan).map(\.key))
    schedulableSince = schedulableSince.filter { schedulable.contains($0.key) }
    for key in schedulable where schedulableSince[key] == nil { schedulableSince[key] = now }
    // The scan changes state only (§3.10): new → Off, gone → Missing, spend lines changed → Needs
    // review. Only the lock holder writes; an unreadable state.json is never touched.
    if let lock, lock.isHeld {
      do {
        try stateStore.update(holding: lock) { scan.applied(to: $0, now: now) }
      } catch PlaybookStoreError.unreadableState {
      } catch {
        note("The scan's changes can't be saved: \(PlaybookRun.describe(error))")
      }
    }
    lastScanned = now
    await refreshPlan(now: now)
    await rebuildNow()
  }

  // MARK: Scheduler

  /// Due slots join the queue; missed slots and clock errors move the watermark (A8, D7).
  private func schedule(now: Date, lock: SchedulerLockHandle, scan: PlaybookLibraryScan) async {
    guard case .readable(let states) = await readState() else {
      nextRuns = [:]
      return
    }
    let plan = PlaybookSchedulePlanner.plan(
      schedulable(scan), states: states, now: now, watchingSince: watchingSince, clock: scheduleClock)
    nextRuns = plan.nextRuns
    for action in plan.actions {
      switch action {
      case .run(let key, let slot):
        guard !isQueuedOrRunning(key), let project = projectFolder(for: key) else { continue }
        queue.append(QueuedRun(key: key, trigger: .scheduled, slot: slot, project: project))
      case .markMissed(let key, let slot):
        await useSlot(key, slot: slot, reason: Self.missedReason, now: now, lock: lock)
      case .resetWatermark(let key, let date):
        await resetWatermark(key, to: date, lock: lock)
      }
    }
  }

  /// The scan's schedulable playbooks, each with when this process started watching it.
  private func schedulable(_ scan: PlaybookLibraryScan) -> [SchedulablePlaybook] {
    PlaybookLibraryBuilder.schedulable(scan).map { $0.watched(since: schedulableSince[$0.key]) }
  }

  /// The next runs the rows show, without acting on them (after a scan or a control).
  func refreshPlan(now: Date) async {
    guard lock?.isHeld == true, let scanned, case .readable(let states) = await readState() else {
      nextRuns = [:]
      return
    }
    nextRuns = PlaybookSchedulePlanner.plan(
      schedulable(scanned), states: states, now: now, watchingSince: watchingSince, clock: scheduleClock
    ).nextRuns
  }

  /// `state.json`, read off the main actor.
  func readState() async -> PlaybookStateReading {
    let store = stateStore
    return await Task.detached(priority: .utility) { store.read() }.value
  }

  static let missedReason =
    "Missed while Corc was closed or the Mac was asleep. The next scheduled run is soon, so it waits for that one."

  static let stoppedBeforeStartReason = "Stopped before it started."

  /// Uses a slot no run takes (a missed slot, D7; a queued scheduled run Chase stopped): the
  /// watermark moves to it first — exactly once even if the record write fails — then a quiet skipped
  /// run records why. No failure counts, nothing notifies. Refused (nothing written) when the slot
  /// was used already or the playbook may no longer run on a schedule.
  func useSlot(_ key: PlaybookKey, slot: Date, reason: String, now: Date, lock: SchedulerLockHandle) async {
    let project = projectFolder(for: key)
    let name = definition(of: key)?.name
    let states = stateStore
    let runs = runStore
    let failure = await Task.detached(priority: .utility) { () -> String? in
      let moved = Flag()
      do {
        try states.update(holding: lock) { states in
          guard let record = states.record(for: key), PlaybookRun.refusal(of: slot, for: record, in: states) == nil,
            record.runningRunID == nil
          else { return states }
          moved.set(true)
          return states.setting(record.settingWatermark(to: slot), for: key)
        }
        guard moved.value, let project else { return nil }
        let runID = try runs.makeRun(for: key, startedAt: now, holding: lock)
        var record = PlaybookRunRecord(
          runID: runID, playbook: key, projectFolder: project.path, trigger: .scheduled, slot: slot, startedAt: now)
        record.playbookName = name
        try runs.save(record.finished(PlaybookRunOutcome(.skipped(reason: reason)), at: now, pausedItself: false), holding: lock)
        return nil
      } catch {
        return PlaybookRun.describe(error)
      }
    }.value
    if let failure { note("A slot of \(key.id) can't be recorded as used: \(failure)") }
  }

  private func resetWatermark(_ key: PlaybookKey, to date: Date, lock: SchedulerLockHandle) async {
    let states = stateStore
    let failure = await Task.detached(priority: .utility) { () -> String? in
      do {
        try states.update(holding: lock) { states in
          guard let record = states.record(for: key), let watermark = record.watermark, watermark > date else {
            return states
          }
          return states.setting(record.settingWatermark(to: date), for: key)
        }
        return nil
      } catch {
        return PlaybookRun.describe(error)
      }
    }.value
    note(failure.map { "\(key.id)'s schedule can't be reset: \($0)" }
      ?? "The clock was behind \(key.id)'s last slot; its schedule starts again from now.")
  }

  // MARK: Queue

  struct QueuedRun: Equatable, Sendable {
    let key: PlaybookKey
    let trigger: RunTrigger
    let slot: Date?
    /// The project folder as the recents opened it.
    let project: URL
    /// Run Now: the spend lines its confirm showed (review L4); the guard refuses others.
    var confirmedSpendLinesHash: String? = nil
  }

  struct RunInFlight {
    let key: PlaybookKey
    let trigger: RunTrigger
    let startedAt: Date
    let control: PlaybookRunControl
    let watch: RunWatch
    let task: Task<Void, Never>
  }

  func isQueuedOrRunning(_ key: PlaybookKey) -> Bool {
    current?.key == key || queue.contains { $0.key == key }
  }

  /// Starts the next queued run when none is in flight. A scheduled one that may no longer take its
  /// slot (turned off, paused, Pause All, used meanwhile) leaves the queue unrecorded: its slot stays
  /// unused, and a later Turn On or Resume sets the watermark to now anyway (A8).
  func drain() {
    guard current == nil, !isQuitting, let lock, lock.isHeld else { return }
    while !queue.isEmpty {
      let next = queue.removeFirst()
      guard mayStill(next) else { continue }
      start(next, lock: lock)
      return
    }
  }

  private func mayStill(_ queued: QueuedRun) -> Bool {
    guard queued.trigger == .scheduled, let slot = queued.slot else { return true }
    guard case .readable(let states) = stateStore.read(), let record = states.record(for: queued.key) else { return false }
    return PlaybookRun.refusal(of: slot, for: record, in: states) == nil
  }

  private func start(_ queued: QueuedRun, lock: SchedulerLockHandle) {
    let now = dependencies.clock()
    let control = PlaybookRunControl()
    let watch = RunWatch()
    let dayKey = scheduleClock.dayKey(for: now)
    let request = PlaybookRunRequest(
      key: queued.key, project: queued.project, trigger: queued.trigger, slot: queued.slot, dayKey: dayKey,
      timeZone: dependencies.timeZone)
    let steps = StickyStopSteps(
      base: dependencies.makeSteps(request, lock, spendGuard(for: queued, dayKey: dayKey, watch: watch)), control: control)
    let didMarkRunning: @Sendable () -> Void = { [weak self] in
      guard let self else { return }
      Task { @MainActor in await self.runMarkedRunning(control: control) }
    }
    let task = Task { [weak self] in
      let report = await PlaybookRun.run(request, steps: steps, control: control, didMarkRunning: didMarkRunning)
      await self?.runEnded(control: control, report: report)
    }
    current = RunInFlight(key: queued.key, trigger: queued.trigger, startedAt: now, control: control, watch: watch, task: task)
  }

  /// The run in flight took its slot: the list shows its record now (QA pass 3 B1). A live run often
  /// ends before the next tick, so waiting for the tick showed none of it.
  private func runMarkedRunning(control: PlaybookRunControl) async {
    guard current?.control === control else { return }
    await rebuildNow()
  }

  /// Step 2's guard: usage refreshed first for a scheduled run (plan §3.8), the D8 caps counted on
  /// the run's day; the account it picks is kept for the mid-run usage stop (A9).
  private func spendGuard(for queued: QueuedRun, dayKey: String, watch: RunWatch) -> PlaybookGuard {
    let usage = dependencies.usage
    let accounts = dependencies.accounts
    let key = queued.key
    let trigger = queued.trigger
    let confirmed = queued.confirmedSpendLinesHash
    return { playbook, states in
      let reading = await usage.reading(refreshing: trigger == .scheduled)
      let record = states.record(for: key) ?? .discovered
      let decision = SpendGuard.decide(
        SpendGuardInput(
          trigger: trigger, playbook: playbook, scan: .valid(spendLinesHash: playbook.spendLinesHash), record: record,
          isPauseAll: states.isPauseAll, isUsageOn: reading.isUsageOn, accounts: accounts, quotas: reading.quotas,
          scheduledRunsToday: states.scheduledRuns(onDay: dayKey),
          playbookScheduledRunsToday: record.scheduledRuns(onDay: dayKey), confirmedSpendLinesHash: confirmed))
      if case .run(let account, _) = decision { watch.setAccount(account) }
      return decision
    }
  }

  private func runEnded(control: PlaybookRunControl, report: PlaybookRunReport) async {
    guard current?.control === control else { return }
    current = nil
    switch report {
    case .finished(let record):
      // A run torn down by quit says nothing now: the next launch's sweep tells its end (A5).
      if !isQuitting, let notice = PlaybookNotice.make(for: record) { onNotice?(notice) }
    case .notStarted(let reason):
      note("A run did not start: \(reason)")
    }
    drain()
    // A scheduled run moved its watermark: the row shows the next slot now, not the slot it took
    // (by then past) until the next tick (QA11).
    await refreshPlan(now: dependencies.clock())
    await rebuildNow()
  }

  /// A9: the scheduled run in flight stops when its account's 5-hour window reached the stop line.
  private func checkMidRunUsage() async {
    guard let running = current, running.trigger == .scheduled, let account = running.watch.account else { return }
    let reading = await dependencies.usage.reading(refreshing: false)
    guard current?.control === running.control,
      MidRunUsageStop.shouldStop(trigger: running.trigger, account: account, reading: reading)
    else { return }
    running.control.stop(.forUsage)
  }

  /// Waits until no run is queued or in flight (tests).
  func waitUntilIdle() async {
    while let running = current {
      await running.task.value
    }
  }

  // MARK: Library

  /// Rebuilds `snapshot` from the scan, `state.json` and the run records (read off the main actor).
  /// Overlapping rebuilds: only the newest one lands.
  func rebuildNow() async {
    rebuildTicket += 1
    let ticket = rebuildTicket
    guard let scan = scanned else { return }
    let folder = dependencies.folder
    let timeZone = dependencies.timeZone
    let input = (
      queued: Set(queue.map(\.key)), inFlight: current.map { (key: $0.key, since: $0.startedAt) }, nextRuns: nextRuns,
      openedFolders: openedFolders,
      isSchedulerElsewhere: lock?.isHeld != true, isUsageOn: dependencies.usage.isUsageOn, lastScanned: lastScanned)
    let holder = lock?.isHeld == true ? lock : nil
    let built = await Task.detached(priority: .utility) {
      let state = PlaybookStateStore(folder: folder).read()
      let store = PlaybookRunStore(folder: folder, timeZone: timeZone)
      // Each playbook's newest run and the runs that matter now, not every run ever (review LOW-5).
      let runs = store.libraryRuns(of: PlaybookLibraryBuilder.rowKeys(scan, state: state), rebuildingWith: holder)
      return PlaybookLibraryBuilder.build(
        PlaybookLibraryBuilder.Input(
          scan: scan, state: state, runs: runs, queued: input.queued, inFlight: input.inFlight,
          nextRuns: input.nextRuns, openedFolders: input.openedFolders, isSchedulerElsewhere: input.isSchedulerElsewhere,
          isUsageOn: input.isUsageOn, lastScanned: input.lastScanned))
    }.value
    guard ticket == rebuildTicket else { return }
    snapshot = built
    onChange?()
  }

  // MARK: Lookups

  /// The listed project that holds `key`, and its scanned playbook.
  func listed(_ key: PlaybookKey) -> (project: ScannedProject, playbook: ScannedPlaybook)? {
    guard let scanned else { return nil }
    for project in scanned.projects where project.place.isListed {
      if let playbook = project.playbooks.first(where: { $0.key == key }) { return (project, playbook) }
    }
    return nil
  }

  func definition(of key: PlaybookKey) -> PlaybookDefinition? {
    guard case .valid(let definition) = listed(key)?.playbook.result else { return nil }
    return definition
  }

  /// The run's project folder, as the recents opened it.
  func projectFolder(for key: PlaybookKey) -> URL? {
    guard let project = listed(key)?.project else { return nil }
    return openedFolders[project.folder.path] ?? project.folder
  }

  func note(_ text: String) {
    onNote?(text)
    notes.append(text)
    if notes.count > Self.notesKept { notes.removeFirst(notes.count - Self.notesKept) }
  }

  private static let notesKept = 50

  // MARK: Quit (O2)

  /// Before the sessions shut down: no new run starts, and the run in flight gets SIGTERM (within the
  /// runner's 50 ms check).
  public func beginQuit() {
    guard !isQuitting else { return }
    isQuitting = true
    quitStartedAt = ProcessInfo.processInfo.systemUptime
    queue.removeAll()
    current?.control.stop(.quit)
  }

  /// After the sessions shut down: waits out what is left of the 0.5 s grace (less if the CLI already
  /// ended), SIGKILLs the CLI's group if it still runs, and records the stop in `run.json`. The copy
  /// and `state.json` are left for the next launch's sweep, which ends the run `stopped` (A5). Bounded
  /// by `PlaybookServiceTunables.quitGrace` plus a few milliseconds.
  public func finishQuit() {
    guard let running = current, let lock, lock.isHeld else { return }
    let inFlight = runInFlightOnDisk(running.key)
    let deadline = (quitStartedAt ?? ProcessInfo.processInfo.systemUptime) + PlaybookServiceTunables.quitGrace
    while ProcessInfo.processInfo.systemUptime < deadline, let process = inFlight?.process,
      QuitKill.isStillRunning(process)
    {
      Thread.sleep(forTimeInterval: Self.quitPoll)
    }
    running.control.kill(.quit)
    if let process = inFlight?.process { QuitKill.killNow(process) }
    if let runID = inFlight?.runID {
      do {
        try runStore.recordStopRequest(.quit, for: running.key, runID: runID, holding: lock)
      } catch {
        note("The quit stop of \(running.key.id) can't be recorded: \(PlaybookRun.describe(error))")
      }
    }
  }

  static let quitPoll: TimeInterval = 0.01

  /// The run `state.json` marks in flight for `key`, and the CLI its record names.
  private func runInFlightOnDisk(_ key: PlaybookKey) -> (runID: String, process: ProcessStartIdentity?)? {
    guard let runID = stateStore.read().states?.record(for: key)?.runningRunID else { return nil }
    let record = (try? runStore.record(for: key, runID: runID)) ?? nil
    return (runID, record?.process)
  }
}

/// What the engine learns about a run in flight from its guard: the account it runs on.
final class RunWatch: @unchecked Sendable {
  private let lock = NSLock()
  private var chosen: Subscription?

  var account: Subscription? { lock.withLock { chosen } }
  func setAccount(_ account: Subscription) { lock.withLock { chosen = account } }
}
