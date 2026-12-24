import Foundation

/// Wall time and awake time at one tick. `awake` is `CLOCK_UPTIME_RAW` seconds
/// (`BoundedProcess.awakeUptime`), which stop while the Mac sleeps: wall time running further than
/// awake time between two ticks means the Mac slept (memory sleep-detection-awake-clock). A long gap
/// between ticks alone is not sleep — App Nap stretches ticks on an awake Mac. `lastWake`: the wall time
/// the Mac last woke (`kern.waketime`), nil when it has not slept since boot or can't be read — a limit
/// written before it was read across a sleep that no tick of its wait saw (review-cx LOW-b).
public struct ResumeClock: Sendable, Equatable {
  public let wall: Date
  public let awake: TimeInterval
  public let lastWake: Date?

  public init(wall: Date, awake: TimeInterval, lastWake: Date? = nil) {
    self.wall = wall
    self.awake = awake
    self.lastWake = lastWake
  }
}

/// The resume's own numbers (plan S4 #4).
public struct ResumeTiming: Sendable, Equatable {
  public let jitter: ClosedRange<TimeInterval>
  public let claudeContinueGrace: TimeInterval
  public let sleepGap: TimeInterval
  /// How long past the later of its due time and its first busy look a typed "continue" waits for a pane that can take it,
  /// before the owner resumes.
  public let paneWait: TimeInterval

  public init(
    jitter: ClosedRange<TimeInterval> = LimitDefaults.resumeJitter,
    claudeContinueGrace: TimeInterval = LimitDefaults.claudeContinueGrace,
    sleepGap: TimeInterval = LimitDefaults.sleepGap,
    paneWait: TimeInterval = LimitDefaults.continuePaneWait
  ) {
    self.jitter = jitter
    self.claudeContinueGrace = claudeContinueGrace
    self.sleepGap = sleepGap
    self.paneWait = paneWait
  }

  /// A point in `jitter` from a random `unit` in 0…1 (out-of-range units clamp).
  func jitter(unit: Double) -> TimeInterval {
    let clamped = unit.isFinite ? min(max(unit, 0), 1) : 0
    return jitter.lowerBound + clamped * (jitter.upperBound - jitter.lowerBound)
  }
}

/// What to do at one tick. Only `typeContinue` is a write, and only `ResumeOwner.typedContinue` gets it.
public enum ResumeStep: Sendable, Equatable {
  /// No limit is waiting.
  case idle
  case waitUntil(Date)
  /// The Mac slept (or its clock moved) since the last tick: re-read the pane and usage, then call
  /// `rechecked()`. Nothing is typed or offered first.
  case recheckFirst
  /// Type "continue" now — once for this reset. The pane is limit-blocked, so this is A1's one
  /// exception, which corc3 records after C0b.
  case typeContinue
  /// The reset passed, but an exact reading taken after it still shows the window full.
  case waitForUsage
  /// The "continue" is due, but the pane can't take it now (a key, an overlay, a screen Corc doesn't know). Nothing is
  /// typed, and this reset isn't used up. Past `until` it is `paneNeverReady`.
  case waitForPane(until: Date)
  /// The pane couldn't take the "continue" for `ResumeTiming.paneWait` past the later of its due time and its first busy
  /// look: the owner resumes.
  case paneNeverReady
  /// Claude's own auto-continue should resume it: watch for `quota_auto_resume_fired` or a turn. Past
  /// `until` it takes the stale path. nil = no reset time to count from.
  case expectClaudeContinue(until: Date?)
  /// The stale path (`LimitResponder.claudeDidNotContinue`): Show Pane only focuses the pane; the owner
  /// chooses there. Corc types nothing.
  case focusPane
  /// Claude's auto-continue is known off or not offered: it waits at its limit screen, which lists paid
  /// options. Banner only; the owner chooses in the pane (A1).
  case limitScreen
  /// Banner only: the owner resumes.
  case leftToOwner
  /// This reset was resumed already: Corc never resumes it again (I14). The banner still shows the
  /// limit; the owner decides.
  case resumed
}

/// The limit a session waits on. Codable: a relaunch takes the wait back as it was (#86 I8, `ResumeSchedule.restoring`).
public struct PendingResume: Codable, Sendable, Equatable {
  public let hit: UsageLimitHit
  public fileprivate(set) var owner: ResumeOwner
  /// Seconds after the reset before a typed "continue" (`ResumeTiming.jitter`), drawn once.
  public let jitter: TimeInterval
  /// Claude said its auto-continue went stale (the Mac slept through the reset).
  public fileprivate(set) var claudeStale: Bool
  /// The first tick that found this "continue" due and the pane busy. The pane wait counts from the later of the due time and
  /// this look, so a limit learned long after its reset still gets its full wait (review-i9 LOW-1).
  public fileprivate(set) var firstDueLook: Date? = nil

  var key: UsageWindowKey {
    UsageWindowKey(subscription: hit.subscription, window: hit.window, resetsAt: hit.resetsAt)
  }

  /// Typing is allowed only for a Codex session while both switches are on now — whatever `owner` says
  /// (I14, A1, A2).
  func mayType(_ capabilities: ResumeCapabilities) -> Bool {
    hit.subscription.provider == .codex && capabilities.mayTypeCodexContinue
  }

  /// When a typed "continue" comes due: the reset plus this wait's jitter. Nil with no upcoming reset: nothing then
  /// proves the window reset, so nothing is ever typed.
  public var continueDue: Date? {
    hit.upcomingReset?.addingTimeInterval(jitter)
  }
}

/// One agent's resume after a usage limit (plan S4 #4, gate A2, fold A, I14). Claude resumes itself
/// through its own setting: Corc only watches; after a stale notice, or no resume within 5 min of
/// the reset, it shows the pane — never types. With the setting known off, not offered or disabled,
/// Claude waits at its limit screen and the owner chooses there. Codex gets one typed "continue" only
/// with `codexWritesEnabled` and `codexLimitContinue` (and not under Ask me): after the reset plus 60–120 s, never before it
/// whatever a reading says, at most once per reset, and never without an upcoming reset time. After
/// the Mac sleeps, re-check first. Who resumes is derived from the hit and the capabilities, never
/// passed in. Pure: the caller keeps the value and replaces it with each answer; times come from the
/// caller's clocks.
public struct ResumeSchedule: Sendable, Equatable {
  public private(set) var pending: PendingResume?
  /// Set by a sleep or a clock jump during a wait, or a wait's limit written before the Mac's last wake;
  /// cleared by `rechecked()` and when the wait ends.
  public private(set) var needsRecheck: Bool
  /// The resets already resumed (I14). Codable, so the caller can keep it across a restart and pass it
  /// back to `init(timing:resumed:)`.
  public private(set) var resumed: [UsageWindowKey]
  /// The newest Claude notice, kept so one that lands before its hit still counts. Forgotten when a
  /// wait ends, so an old disabled notice never marks a later limit.
  public private(set) var lastClaudeNotice: ClaudeAutoResumeNotice?
  /// The pending wait's newest tick; nil while nothing waits, so a sleep between two waits is no wake
  /// of the next one (review-f4 N1).
  private(set) var lastTick: ResumeClock?
  public let timing: ResumeTiming

  public init(timing: ResumeTiming = ResumeTiming(), resumed: [UsageWindowKey] = []) {
    self.timing = timing
    pending = nil
    needsRecheck = false
    self.resumed = resumed
    lastClaudeNotice = nil
    lastTick = nil
  }

  /// A limit hit: wait on it. Who resumes comes from `capabilities` and `policy` for the hit's own
  /// provider, with the newest Claude notice applied. `jitterUnit` is a random number in 0…1 from the
  /// caller. A hit for a reset that was already resumed stays resumed.
  public func waiting(
    for hit: UsageLimitHit, capabilities: ResumeCapabilities, policy: LimitPolicy, jitterUnit: Double,
    at clock: ResumeClock
  ) -> ResumeSchedule {
    let owner = capabilities.resumeOwner(
      for: hit.subscription.provider, policy: policy, lastClaudeNotice: lastClaudeNotice)
    return waiting(for: hit, owner: owner, jitterUnit: jitterUnit, at: clock)
  }

  /// The same with the owner given. Internal: only tests reach it, to prove `tick`'s own guard. A new wait
  /// for a limit written before the Mac's last wake re-checks first: it was read across a sleep that no
  /// tick of it saw (review-cx LOW-b). A limit written since the wake owes none (review-f4 N1).
  func waiting(for hit: UsageLimitHit, owner: ResumeOwner, jitterUnit: Double, at clock: ResumeClock) -> ResumeSchedule {
    var next = noting(clock)
    if pending == nil, let wake = clock.lastWake, hit.observedAt < wake { next.needsRecheck = true }
    var wait = PendingResume(hit: hit, owner: owner, jitter: timing.jitter(unit: jitterUnit), claudeStale: false)
    // A rewait for the same due time (the hit's window changed, its reset did not) is the same pane wait: keep its first busy look.
    if let due = wait.continueDue, due == pending?.continueDue { wait.firstDueLook = pending?.firstDueLook }
    next.pending = wait
    next.lastTick = clock
    return next
  }

  /// A wait saved before a relaunch, taken back (#86 I8): `pending` as it was saved (its owner, jitter, first busy look and Claude's
  /// stale mark), with Claude's newest notice; the resets already resumed come with `init(timing:resumed:)`. No tick of the old
  /// process is kept — its awake clock is gone with it, or with the Mac — so this is the restored wait's first tick, and a limit
  /// written before the Mac's last wake re-checks first, as a new wait does (review-cx LOW-b).
  public func restoring(
    _ pending: PendingResume, lastClaudeNotice: ClaudeAutoResumeNotice?, at clock: ResumeClock
  ) -> ResumeSchedule {
    var next = self
    next.pending = pending
    next.lastClaudeNotice = lastClaudeNotice
    next.needsRecheck = clock.lastWake.map { pending.hit.observedAt < $0 } ?? false
    next.lastTick = clock
    return next
  }

  /// A Claude `quota_auto_resume_*` notice: fired = it resumed; stale = the stale path; disabled = the
  /// setting is off after all, so Claude waits at its limit screen. Kept for a hit that comes later.
  public func claudeNoticed(_ notice: ClaudeAutoResumeNotice) -> ResumeSchedule {
    var next = self
    next.lastClaudeNotice = notice
    if notice == .fired { return next.resumeSeen() }
    guard pending?.owner == .claudeAutoContinue else { return next }
    if notice == .stale { next.pending?.claudeStale = true }
    if notice == .disabled { next.pending?.owner = .limitScreen }
    return next
  }

  /// The session resumed: a clean turn end, Claude's fired notice, or the owner's own input. This reset
  /// is done.
  public func resumeSeen() -> ResumeSchedule {
    guard let pending else { return self }
    var next = withoutWait()
    if !resumed.contains(where: { $0.isSameWindow(as: pending.key) }) { next.resumed.append(pending.key) }
    return next
  }

  /// The session left this wait without resuming (it handed off to another account): drop it. The
  /// reset is not marked resumed.
  public func cleared() -> ResumeSchedule {
    withoutWait()
  }

  /// No wait: its notice, its clocks and any re-check it still owed end with it.
  private func withoutWait() -> ResumeSchedule {
    var next = self
    next.pending = nil
    next.lastClaudeNotice = nil
    next.needsRecheck = false
    next.lastTick = nil
    return next
  }

  /// The caller re-read the pane and usage after a wake.
  public func rechecked() -> ResumeSchedule {
    var next = self
    next.needsRecheck = false
    return next
  }

  /// `quota`: the blocked account's newest reading, or nil (usage off or none yet). `capabilities`: the
  /// current ones — turning `codexWritesEnabled` or `codexLimitContinue` off mid-wait stops a pending typed
  /// "continue". `isPaneReady`: whether the pane could take the "continue" now; asked only once it is due.
  public func tick(
    at clock: ResumeClock, quota: LaunchQuota?, capabilities: ResumeCapabilities, isPaneReady: Bool = true
  ) -> (schedule: ResumeSchedule, step: ResumeStep) {
    var next = noting(clock)
    guard let pending = next.pending else { return (next, .idle) }
    if next.resumed.contains(where: { $0.isSameWindow(as: pending.key) }) { return (next, .resumed) }
    if next.needsRecheck { return (next, .recheckFirst) }
    let now = clock.wall
    switch pending.owner {
    case .owner:
      guard let reset = pending.hit.upcomingReset, now < reset else { return (next, .leftToOwner) }
      return (next, .waitUntil(reset))
    case .claudeAutoContinue:
      return (next, claudeStep(pending, now: now))
    case .limitScreen:
      return (next, .limitScreen)
    case .typedContinue:
      // Never typed into Claude, nor into Codex without the flag; never without an upcoming reset:
      // nothing then proves the window reset.
      guard pending.mayType(capabilities), let reset = pending.hit.upcomingReset, let due = pending.continueDue else {
        return (next, .leftToOwner)
      }
      guard now >= due else { return (next, .waitUntil(due)) }
      if isStillFull(pending, reset: reset, quota: quota) { return (next, .waitForUsage) }
      guard isPaneReady else {
        let firstLook = pending.firstDueLook ?? now
        next.pending?.firstDueLook = firstLook
        let until = max(due, firstLook).addingTimeInterval(timing.paneWait)
        return (next, now < until ? .waitForPane(until: until) : .paneNeverReady)
      }
      return (next.resumeSeen(), .typeContinue)
    }
  }

  // MARK: Steps

  /// Before the reset nothing happens, even after a stale notice. After it, Claude has
  /// `claudeContinueGrace` to continue on its own; then, or at once after a stale notice, the stale path.
  private func claudeStep(_ pending: PendingResume, now: Date) -> ResumeStep {
    guard let reset = pending.hit.upcomingReset else {
      return pending.claudeStale ? .focusPane : .expectClaudeContinue(until: nil)
    }
    guard now >= reset else { return .waitUntil(reset) }
    let until = reset.addingTimeInterval(timing.claudeContinueGrace)
    return pending.claudeStale || now >= until ? .focusPane : .expectClaudeContinue(until: until)
  }

  /// An exact reading taken after the reset still shows a window full — the hit's own, the 5-hour, the
  /// weekly or the session model's bucket — so a "continue" would fail again (review-f4 B4).
  private func isStillFull(_ pending: PendingResume, reset: Date, quota: LaunchQuota?) -> Bool {
    guard let exact = ExactQuota(quota), exact.observedAt >= reset else { return false }
    let used = [exact.used(pending.hit.window), exact.fiveHour, exact.weekly].compactMap { $0 }
    return used.contains { $0 >= 1 }
  }

  /// Record this tick's clocks; a sleep or a clock jump since the pending wait's last tick sets
  /// `needsRecheck`. With nothing waiting no tick is kept: drift counts only between ticks of one wait.
  private func noting(_ clock: ResumeClock) -> ResumeSchedule {
    guard pending != nil else { return self }
    var next = self
    if let last = lastTick {
      let drift = clock.wall.timeIntervalSince(last.wall) - (clock.awake - last.awake)
      if abs(drift) > timing.sleepGap { next.needsRecheck = true }
    }
    next.lastTick = clock
    return next
  }
}
