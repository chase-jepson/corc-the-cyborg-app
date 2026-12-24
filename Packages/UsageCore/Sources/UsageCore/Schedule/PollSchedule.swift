import Foundation
import SessionAllocation

/// Poll timing for one account (plan §3 Refresh, A7).
public struct PollPolicy: Sendable, Equatable {
  public let baseInterval: TimeInterval
  /// Wait after the 1st, 2nd, 3rd… failure in a row; the last step is the cap (UseAI's schedule).
  public let backoffSteps: [TimeInterval]
  /// "Refresh now" starts at most one probe per this interval.
  public let refreshDebounce: TimeInterval
  /// Poll this long after a known reset time, so the reset has landed. Must exceed the ~0.6 s
  /// jitter in reported reset times (S0 finding 3).
  public let resetGrace: TimeInterval
  /// While a reading still reports a reset that has passed, poll this often…
  public let rolloverInterval: TimeInterval
  /// …for at most this long after that reset.
  public let rolloverWindow: TimeInterval
  /// The wake-from-sleep poll waits a random 0…this, so accounts do not all poll at once.
  public let maxWakeJitter: TimeInterval
  /// A wake this soon after the last accepted wake is ignored, so a burst of wakes polls once.
  public let wakeDebounce: TimeInterval
  /// A Codex account this full (any window, 0…1) after a good reading… (core-three F4 #4)
  public let nearLimitFraction: Double
  /// …polls this often: Codex has no status line, so a poll is how its panes learn how close it is.
  public let nearLimitInterval: TimeInterval

  public init(
    baseInterval: TimeInterval = 300,
    backoffSteps: [TimeInterval] = [300, 600, 1_200, 1_800],
    refreshDebounce: TimeInterval = 30,
    resetGrace: TimeInterval = 5,
    rolloverInterval: TimeInterval = 30,
    rolloverWindow: TimeInterval = 600,
    maxWakeJitter: TimeInterval = 30,
    wakeDebounce: TimeInterval = 60,
    nearLimitFraction: Double = 0.80,
    nearLimitInterval: TimeInterval = 60
  ) {
    precondition(!backoffSteps.isEmpty, "backoffSteps needs at least one step")
    self.baseInterval = baseInterval
    self.backoffSteps = backoffSteps
    self.refreshDebounce = refreshDebounce
    self.resetGrace = resetGrace
    self.rolloverInterval = rolloverInterval
    self.rolloverWindow = rolloverWindow
    self.maxWakeJitter = maxWakeJitter
    self.wakeDebounce = wakeDebounce
    self.nearLimitFraction = nearLimitFraction
    self.nearLimitInterval = nearLimitInterval
  }

  /// Whether an account of `provider` polls faster near its limit: Codex only. A Claude pane's status
  /// line reports its account's rate limits on every update (PF12), so Claude needs no extra probe.
  static func pollsFastNearLimit(_ provider: Provider?) -> Bool {
    provider == .codex
  }
}

/// What the store does after asking the schedule.
public enum PollAction: Sendable, Equatable {
  /// Spawn one probe now. The schedule already counts it as in flight.
  case startProbe
  /// A probe is already running; wait for its result instead of spawning another.
  case joinInFlight
  /// Nothing to do until this time.
  case wait(until: Date)
}

/// One account's poll timing as a value: the store keeps one per account and feeds it events.
/// It never starts a process itself, so every rule here is testable with plain dates.
public struct PollSchedule: Sendable, Equatable {
  public let policy: PollPolicy
  /// The account's provider; it decides the near-limit cadence (`PollPolicy.pollsFastNearLimit`).
  public let provider: Provider?
  public private(set) var isInFlight = false
  public private(set) var consecutiveFailures = 0
  public private(set) var nextPollAt: Date
  private var lastRefreshAt: Date?
  private var lastWakeAt: Date?
  /// When the last probe finished, for `readingRequested`'s debounce.
  private var lastFinishedAt: Date?

  public init(policy: PollPolicy = PollPolicy(), firstPollAt: Date, provider: Provider? = nil) {
    self.policy = policy
    self.provider = provider
    self.nextPollAt = firstPollAt
  }

  /// The automatic poll check.
  public mutating func tick(now: Date) -> PollAction {
    if isInFlight { return .joinInFlight }
    guard now >= nextPollAt else { return .wait(until: nextPollAt) }
    isInFlight = true
    return .startProbe
  }

  /// "Refresh now": joins a running probe; otherwise polls, at most once per `refreshDebounce`.
  /// It does not wait out a failure backoff — Chase asked — but the debounce still caps a burst.
  public mutating func refreshRequested(now: Date) -> PollAction {
    if isInFlight { return .joinInFlight }
    if let lastRefreshAt, now.timeIntervalSince(lastRefreshAt) < policy.refreshDebounce {
      return .wait(until: lastRefreshAt.addingTimeInterval(policy.refreshDebounce))
    }
    lastRefreshAt = now
    isInFlight = true
    return .startProbe
  }

  /// A sign-in session for this account just ended (provider parity PP4, R2): poll now, past the
  /// refresh debounce and any failure backoff — the newest failure may predate the sign-in. One call per
  /// sign-in, so nothing bursts. Joins a probe that is already running; the monitor then asks again.
  public mutating func signInEnded(now: Date) -> PollAction {
    if isInFlight { return .joinInFlight }
    lastRefreshAt = now
    isInFlight = true
    return .startProbe
  }

  /// A probe (or the rollout fallback) finished. Every failure — a timeout included — backs off;
  /// nothing respawns right away (A7). A replayed snapshot is a failed fetch in disguise (S0
  /// finding 1: 429 or rejected sign-in), so it backs off too.
  public mutating func probeFinished(_ outcome: ProbeOutcome, now: Date) {
    isInFlight = false
    lastFinishedAt = now
    switch outcome {
    case .failure:
      backOff(now: now)
    case .reading(let reading) where reading.source == .fallbackSnapshot:
      backOff(now: now)
    case .unsupported:
      consecutiveFailures = 0
      nextPollAt = now.addingTimeInterval(policy.baseInterval)
    case .reading(let reading):
      consecutiveFailures = 0
      nextPollAt = nextPollAfterSuccess(reading, now: now)
    }
  }

  private mutating func backOff(now: Date) {
    consecutiveFailures += 1
    let step = policy.backoffSteps[min(consecutiveFailures, policy.backoffSteps.count) - 1]
    nextPollAt = now.addingTimeInterval(step)
  }

  /// A limit watch needs a reading soon (core-three F4: a Codex "continue" after a wake waits for one,
  /// review-f4 B2): the next poll comes now — at the earliest `refreshDebounce` after the last one
  /// finished, so several panes asking at one wake poll once. A running probe is joined and a failure
  /// backoff holds (A7). Unlike "Refresh now" it checks no sign-in.
  public mutating func readingRequested(now: Date) {
    guard !isInFlight, consecutiveFailures == 0 else { return }
    let earliest = lastFinishedAt.map { max(now, $0.addingTimeInterval(policy.refreshDebounce)) } ?? now
    nextPollAt = min(nextPollAt, earliest)
  }

  /// Wake from sleep: the store reclassifies first, then this schedules one jittered poll.
  /// `jitterFraction` is 0…1 (injected so tests are exact). A running backoff still holds. A wake
  /// within `wakeDebounce` of the last accepted one is ignored (A7: a wake storm must not become a
  /// probe storm). Returns whether this wake was accepted.
  @discardableResult
  public mutating func didWake(now: Date, jitterFraction: Double) -> Bool {
    if let lastWakeAt, abs(now.timeIntervalSince(lastWakeAt)) < policy.wakeDebounce { return false }
    lastWakeAt = now
    let fraction = min(max(jitterFraction, 0), 1)
    let wakePoll = now.addingTimeInterval(fraction * policy.maxWakeJitter)
    nextPollAt = consecutiveFailures > 0 ? max(wakePoll, nextPollAt) : wakePoll
    return true
  }

  /// Usage turned off and on again (A8). The probe that was running no longer counts. A failure
  /// backoff still holds (A7), so an account that just timed out is not respawned; otherwise the next
  /// poll is now. The refresh and wake debounces carry over.
  public func restarted(now: Date) -> PollSchedule {
    var schedule = self
    schedule.isInFlight = false
    schedule.nextPollAt = consecutiveFailures > 0 ? max(now, nextPollAt) : now
    return schedule
  }

  /// Base interval, pulled in to just after the next known reset, and to `nearLimitInterval` for a
  /// Codex account near its limit. If the reading still reports a reset that has already passed, the
  /// rollover has not shown yet: poll fast for a while. Only a good reading gets here, so a failure
  /// backoff always holds (A7).
  private func nextPollAfterSuccess(_ reading: UsageReading, now: Date) -> Date {
    // Reset times jitter by ~0.6 s between fetches (S0 finding 3); `resetGrace` covers that.
    let resets = reading.resetDates
    let rolloverPending = resets.contains { $0 <= now && now.timeIntervalSince($0) < policy.rolloverWindow }
    if rolloverPending { return now.addingTimeInterval(policy.rolloverInterval) }
    let afterNextReset = resets.filter { $0 > now }.min().map { $0.addingTimeInterval(policy.resetGrace) }
    let isNearLimit = PollPolicy.pollsFastNearLimit(provider) && reading.peakFraction >= policy.nearLimitFraction
    let interval = isNearLimit ? min(policy.nearLimitInterval, policy.baseInterval) : policy.baseInterval
    let base = now.addingTimeInterval(interval)
    return afterNextReset.map { min($0, base) } ?? base
  }
}

extension UsageReading {
  /// The fullest window of this reading, model buckets included, as a consumed fraction (0 with none).
  var peakFraction: Double {
    ([fiveHour, weekly] + perModel.values.map(Optional.some)).compactMap { $0?.usedPercent }.max().map { $0 / 100 } ?? 0
  }
}
