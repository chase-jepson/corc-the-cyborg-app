import Foundation
import Observation
import SessionAllocation

/// Time as the monitor sees it, injected so tests never wait on a real clock.
public struct UsageClock: Sendable {
  public let now: @Sendable () -> Date
  public let sleep: @Sendable (TimeInterval) async throws -> Void
  /// 0…1, for the wake-from-sleep poll jitter.
  public let jitterFraction: @Sendable () -> Double

  public init(
    now: @escaping @Sendable () -> Date,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
    jitterFraction: @escaping @Sendable () -> Double
  ) {
    self.now = now
    self.sleep = sleep
    self.jitterFraction = jitterFraction
  }

  /// What loop sleeps run on. It stops while the Mac sleeps, so after a wake each loop still has the
  /// rest of its sleep and the wake path (`didWake`, with jitter) owns the post-wake poll. On
  /// `Task.sleep`'s default `ContinuousClock` every loop's sleep ran out during system sleep, so all
  /// accounts probed together at wake, before any jitter applied.
  static let loopSleepClock = SuspendingClock()

  public static let system = UsageClock(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: loopSleepClock) },
    jitterFraction: { Double.random(in: 0...1) })
}

/// The live usage engine behind the app's `UsageStore` (plan §3, S2.3): one poll loop per account
/// driven by `PollSchedule`, "Refresh now", the wake-from-sleep hook, and the published per-account
/// state. Every probe goes through the injected runner, so tests prove what runs and what does not.
///
/// While usage is off NOTHING polls: no loop runs, and refresh and wake do nothing (Q2, A8).
@MainActor
@Observable
public final class UsageMonitor {
  /// The longest a loop sleeps between checks, so states age (fresh → stale) on time and a schedule
  /// changed by a refresh is picked up soon.
  public static let maxLoopSleep: TimeInterval = 30
  static let minLoopSleep: TimeInterval = 1

  public private(set) var isEnabled: Bool
  /// One entry per account, in the order the probes were given.
  public private(set) var accounts: [AccountUsage] = []

  /// One per account, in the order given; a repeated account keeps its first probe.
  @ObservationIgnored private let probes: [UsageAccountProbe]
  @ObservationIgnored private let runner: any ProbeRunning
  @ObservationIgnored private let optIn: UsageOptIn
  @ObservationIgnored private let pollPolicy: PollPolicy
  /// The age limits every account is classified with — also what the sidebar dates its rows by.
  @ObservationIgnored public let freshnessPolicy: FreshnessPolicy
  @ObservationIgnored private let clock: UsageClock
  @ObservationIgnored private var slots: [Subscription: Slot] = [:]
  /// Bumped on every on/off switch, so a probe started before the switch cannot publish after it.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var isStarted = false
  @ObservationIgnored private var thresholdTracker = ThresholdTracker()
  /// One continuation per live `makeThresholdAlerts()` stream.
  @ObservationIgnored private var alertSubscribers: [UUID: AsyncStream<ThresholdAlert>.Continuation] = [:]
  /// Told each time a probe's result is published, with the account as it now reads. The app hands
  /// it to the sign-in check (`SignInMonitor.usageDidRead`).
  @ObservationIgnored public var didFinishProbe: (@MainActor (AccountUsage) -> Void)?

  private struct Slot {
    var schedule: PollSchedule
    var lastOutcome: ProbeOutcome?
    /// When `lastOutcome` arrived.
    var lastOutcomeAt: Date?
    /// The running probe. Kept across an off/on switch so a new probe waits for the old one — at
    /// most one probe per account ever runs (A7).
    var inFlight: Task<Void, Never>?
    var loop: Task<Void, Never>?
  }

  public init(
    probes: [UsageAccountProbe], runner: any ProbeRunning, optIn: UsageOptIn,
    pollPolicy: PollPolicy = PollPolicy(), freshnessPolicy: FreshnessPolicy? = nil, clock: UsageClock = .system
  ) {
    var seen = Set<Subscription>()
    self.probes = probes.filter { seen.insert($0.subscription).inserted }
    self.runner = runner
    self.optIn = optIn
    self.pollPolicy = pollPolicy
    self.freshnessPolicy = freshnessPolicy ?? FreshnessPolicy(pollInterval: pollPolicy.baseInterval)
    self.clock = clock
    self.isEnabled = optIn.isEnabled
    let now = clock.now()
    for probe in self.probes {
      slots[probe.subscription] = Slot(
        schedule: PollSchedule(policy: pollPolicy, firstPollAt: now, provider: probe.subscription.provider))
    }
    publish()
  }

  public var subscriptions: [Subscription] { probes.map(\.subscription) }

  public func account(for subscription: Subscription) -> AccountUsage? {
    accounts.first { $0.subscription == subscription }
  }

  /// Facts for `LaunchAdvisor`, one per account.
  public var quotaFacts: [Subscription: MappedQuota] {
    Dictionary(uniqueKeysWithValues: accounts.map { ($0.subscription, $0.quota) })
  }

  /// A new subscription to threshold crossings (75 %, 90 %) from fresh readings: one event per
  /// account, window and threshold, per window (`ThresholdTracker`). Every subscriber gets every
  /// crossing from now on; the newest 64 are kept if it falls behind. Ending the consuming task
  /// (a view's `.task` going away) ends only this stream, and the monitor drops it.
  public func makeThresholdAlerts() -> AsyncStream<ThresholdAlert> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: ThresholdAlert.self, bufferingPolicy: .bufferingNewest(64))
    let id = UUID()
    alertSubscribers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.alertSubscribers[id] = nil }
    }
    return stream
  }

  /// Live `makeThresholdAlerts()` streams.
  var alertSubscriberCount: Int { alertSubscribers.count }

  /// A limit watch needs `subscription`'s reading soon (core-three F4, review-f4 B2): its next poll
  /// comes now, through the schedule's own rules — never past a failure backoff (A7), never a second
  /// probe, at most one per `refreshDebounce`. Its loop picks the new time up within `maxLoopSleep`.
  /// Off: nothing.
  public func requestReading(_ subscription: Subscription) {
    guard isEnabled, var slot = slots[subscription] else { return }
    slot.schedule.readingRequested(now: clock.now())
    slots[subscription] = slot
  }

  /// Starts the poll loops (app launch). Does nothing while usage is off.
  public func start() {
    isStarted = true
    guard isEnabled else { return }
    startLoops()
  }

  /// Stops every poll loop at once (app quit, tests), and stops a running probe too (its process
  /// group is killed) so no usage CLI outlives the app. Usage stays on; `start()` resumes the loops.
  public func stop() {
    isStarted = false
    for subscription in subscriptions {
      slots[subscription]?.loop?.cancel()
      slots[subscription]?.loop = nil
      slots[subscription]?.inFlight?.cancel()
    }
  }

  /// "Show usage" / "Turn usage off". Remembered across launches. Off stops every loop at once and
  /// stops a running probe too (its process group is killed) — off is the manual fallback, so a
  /// stuck CLI must not linger until its timeout. A result from before the switch is dropped.
  public func setEnabled(_ enabled: Bool) {
    optIn.isEnabled = enabled
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    generation += 1
    for slot in slots.values {
      slot.loop?.cancel()
      if !enabled { slot.inFlight?.cancel() }
    }
    restartSlots()
    publish()
    if enabled, isStarted { startLoops() }
  }

  /// "Refresh now": joins a running probe, else polls (debounced by `PollSchedule`). Returns when
  /// every probe it started or joined has finished.
  public func refresh() async {
    guard isEnabled else { return }
    let now = clock.now()
    var waits: [Task<Void, Never>] = []
    for subscription in subscriptions {
      guard var slot = slots[subscription] else { continue }
      let action = slot.schedule.refreshRequested(now: now)
      slots[subscription] = slot
      switch action {
      case .startProbe: waits.append(launch(subscription))
      case .joinInFlight: if let running = slot.inFlight { waits.append(running) }
      case .wait: break
      }
    }
    publish()
    for wait in waits { await wait.value }
  }

  /// A sign-in session for `subscription` just ended (provider parity PP4, R2): read that account now,
  /// past "Refresh now"'s debounce and its failure backoff, so the next launch form sees the new sign-in
  /// instead of the old "not signed in". A probe already running started before the sign-in ended: wait
  /// for it, then probe again (or join one that started since). Returns when that probe ends.
  public func refreshAfterSignIn(_ subscription: Subscription) async {
    for pass in 0..<2 {
      guard isEnabled, var slot = slots[subscription] else { return }
      let action = slot.schedule.signInEnded(now: clock.now())
      slots[subscription] = slot
      switch action {
      case .startProbe:
        await launch(subscription).value
        return
      case .joinInFlight:
        await slot.inFlight?.value
        // The second pass joins only a probe that started after this call: that one is new enough.
        if pass == 1 { return }
      case .wait:
        return
      }
    }
  }

  /// Wake from sleep (A7): reclassify first — hours-old numbers must not show as current — then
  /// schedule one jittered poll per account. A wake right after another is ignored (`wakeDebounce`).
  public func didWake() {
    guard isEnabled else { return }
    publish()
    let now = clock.now()
    var isAccepted = false
    for subscription in subscriptions {
      let accepted = slots[subscription]?.schedule.didWake(now: now, jitterFraction: clock.jitterFraction())
      isAccepted = isAccepted || accepted == true
    }
    if isAccepted, isStarted { startLoops() }
  }

  // MARK: Loop

  /// One loop per account; a restarted loop replaces (cancels) the old one. A loop holds the
  /// monitor only weakly between passes, so a monitor nobody keeps stops polling at its next pass.
  ///
  /// Every pass sleeps on the clock, at least `minLoopSleep`, even right after a probe. A pass that
  /// skipped the sleep could run forever without giving up the main actor: joining a probe that has
  /// already finished does not suspend, so a schedule stuck "in flight" froze the main thread at
  /// 100 % CPU, and a zero poll interval spawned probes back to back.
  private func startLoops() {
    let clock = clock
    for subscription in subscriptions {
      slots[subscription]?.loop?.cancel()
      slots[subscription]?.loop = Task { [weak self] in
        while !Task.isCancelled {
          guard let delay = await self?.step(subscription) else { return }
          do {
            try await clock.sleep(max(delay, Self.minLoopSleep))
          } catch {
            return
          }
        }
      }
    }
  }

  /// One pass of an account's loop. Returns how long to sleep before the next pass, or nil when the
  /// loop must stop (usage off, unknown account).
  func step(_ subscription: Subscription) async -> TimeInterval? {
    guard isEnabled, var slot = slots[subscription] else { return nil }
    let now = clock.now()
    let action = slot.schedule.tick(now: now)
    slots[subscription] = slot
    switch action {
    case .startProbe:
      await launch(subscription).value
      return 0
    case .joinInFlight:
      guard let running = slot.inFlight else { return Self.maxLoopSleep }
      await running.value
      return 0
    case .wait(let until):
      publish()
      return min(max(until.timeIntervalSince(now), Self.minLoopSleep), Self.maxLoopSleep)
    }
  }

  /// Starts one probe. The schedule already counts it as in flight.
  private func launch(_ subscription: Subscription) -> Task<Void, Never> {
    guard let probe = probes.first(where: { $0.subscription == subscription }) else {
      return Task {}
    }
    let previous = slots[subscription]?.inFlight
    let generation = generation
    let runner = runner
    let now = clock.now
    let task = Task { [weak self] in
      await previous?.value
      // Usage may have gone off (and on) while this probe waited its turn: then it never starts.
      guard self?.isCurrent(generation) == true else { return }
      let outcome = await probe.probe(using: runner, now: now)
      self?.finish(subscription, outcome, generation: generation)
    }
    slots[subscription]?.inFlight = task
    publish()
    return task
  }

  /// A probe started under this generation may still start and publish: usage is on and has not been
  /// switched since.
  private func isCurrent(_ generation: Int) -> Bool {
    generation == self.generation && isEnabled
  }

  private func finish(_ subscription: Subscription, _ outcome: ProbeOutcome, generation: Int) {
    guard isCurrent(generation), var slot = slots[subscription] else { return }
    let now = clock.now()
    slot.schedule.probeFinished(outcome, now: now)
    slot.lastOutcome = outcome
    slot.lastOutcomeAt = now
    slot.inFlight = nil
    slots[subscription] = slot
    publish()
    guard let account = account(for: subscription) else { return }
    for alert in thresholdTracker.alerts(for: account.state, subscription: subscription) {
      alertSubscribers.values.forEach { $0.yield(alert) }
    }
    didFinishProbe?(account)
  }

  // MARK: State

  /// Usage switched off or on. Each account keeps its last result (hidden while off) and its failure
  /// backoff (A7), so off → on never respawns a probe that just timed out. Running probes are kept
  /// only to chain on: at most one probe per account ever runs.
  private func restartSlots() {
    let now = clock.now()
    for subscription in subscriptions {
      guard let slot = slots[subscription] else { continue }
      slots[subscription] = Slot(
        schedule: slot.schedule.restarted(now: now), lastOutcome: slot.lastOutcome,
        lastOutcomeAt: slot.lastOutcomeAt, inFlight: slot.inFlight)
    }
  }

  /// Reclassifies every account against the clock and publishes only when something changed.
  private func publish() {
    let now = clock.now()
    let updated = subscriptions.map { subscription in
      let slot = slots[subscription]
      let state = FreshnessClassifier.classify(
        isEnabled: isEnabled, lastOutcome: slot?.lastOutcome, now: now, policy: freshnessPolicy)
      return AccountUsage(
        subscription: subscription,
        state: state,
        quota: QuotaFactsMapper.map(state, subscription: subscription, now: now),
        failure: isEnabled ? Self.failure(of: slot?.lastOutcome) : nil,
        isRefreshing: isEnabled && (slot?.schedule.isInFlight ?? false),
        outcomeAt: isEnabled ? slot?.lastOutcomeAt : nil)
    }
    if updated != accounts { accounts = updated }
  }

  /// The typed failure of the newest probe, kept for readiness (A6): `UsageState` keeps only its text.
  private static func failure(of outcome: ProbeOutcome?) -> UsageFailure? {
    guard case .failure(let failure) = outcome else { return nil }
    return failure
  }

  // MARK: Test access

  func schedule(for subscription: Subscription) -> PollSchedule? {
    slots[subscription]?.schedule
  }

  /// The account's newest probe task (running, queued, or finished).
  func probeTask(for subscription: Subscription) -> Task<Void, Never>? {
    slots[subscription]?.inFlight
  }
}
