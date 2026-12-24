import Foundation
import Observation
import SessionAllocation

/// The sign-in check's answers (provider parity PP5, Q6: checked with usage on or off). The app asks
/// for a check at launch, after wake, when Settings ▸ Agents shows, on Refresh now, and again when a
/// sign-in session ends or usage starts reading a plan (`usageDidRead`). Each account keeps its newest
/// answer and when it came; anything unclear reads `unknown`, never "signed out", and replaces an older
/// answer — an old "signed out" must not outlive a check that could not tell.
///
/// At most one check per account runs: a request while one runs joins it. A snapshot run never checks.
@MainActor
@Observable
public final class SignInMonitor {
  /// One account's newest answer and when the check gave it.
  public struct Answer: Sendable, Equatable {
    public let signal: SignInSignal
    public let at: Date
  }

  /// The newest answer per account. An account never checked has none (`unknown`).
  public private(set) var answers: [Subscription: Answer] = [:]

  /// One per account, in the order given; a repeated account keeps its first probe.
  @ObservationIgnored private let probes: [SignInProbe]
  @ObservationIgnored private let runner: any SignInRunning
  @ObservationIgnored private let runsChecks: Bool
  /// The newest check per account: running, or finished but not yet cleared (a stopped one).
  @ObservationIgnored private var checks: [Subscription: Check] = [:]
  /// Bumped by `stop()`, so a check started before it cannot publish after it.
  @ObservationIgnored private var generation = 0
  /// What usage last said about each account (`usageDidRead`), to see it turn.
  @ObservationIgnored private var usageSignals: [Subscription: SignInSignal] = [:]
  @ObservationIgnored private let now: @Sendable () -> Date

  private struct Check {
    let task: Task<Void, Never>
    let generation: Int
  }

  /// `runsChecks` is false in a snapshot run: then no check ever starts. `now` dates each answer, on the
  /// same wall clock as usage's (`UsageClock`).
  public init(
    probes: [SignInProbe], runner: any SignInRunning, runsChecks: Bool,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    var seen = Set<Subscription>()
    self.probes = probes.filter { seen.insert($0.subscription).inserted }
    self.runner = runner
    self.runsChecks = runsChecks
    self.now = now
  }

  public func signal(for subscription: Subscription) -> SignInSignal {
    answers[subscription]?.signal ?? .unknown
  }

  /// When the newest check for `subscription` answered; nil before one has, or when it could not tell —
  /// an unknown answer has no time to weigh.
  public func checkedAt(for subscription: Subscription) -> Date? {
    guard let answer = answers[subscription], answer.signal != .unknown else { return nil }
    return answer.at
  }

  /// Usage just read `account` (`UsageMonitor.didFinishProbe`). When usage turns to "signed in to a plan"
  /// while this account's newest check said "signed out" or "not signed in to a plan", the sign-in
  /// changed since — a sign-in from a terminal — so check again (review-pp5 LOW-1). Only the turn
  /// counts: a reading that stays "signed in" never checks again, so two sources that keep
  /// disagreeing cannot keep starting checks.
  public func usageDidRead(_ account: AccountUsage) {
    let signal = ReadinessSignalMapper.signal(for: account)
    let previous = usageSignals.updateValue(signal, forKey: account.subscription)
    guard signal == .signedIn, previous != .signedIn,
      let answer = answers[account.subscription],
      answer.signal == .signedOut || answer.signal == .noSubscriptionSignIn
    else { return }
    _ = check(account.subscription)
  }

  /// App launch, wake, Settings ▸ Agents opening: checks every account, joining a check already
  /// running. Returns when every check it started or joined has ended.
  public func checkAll() async {
    let tasks = probes.map { check($0.subscription) }
    for task in tasks { await task.value }
  }

  /// A sign-in session for `subscription` just ended. A check already running started before it
  /// ended: wait for it, then check again — or join a check that started since. Returns when that
  /// check ends.
  public func checkAfterSignIn(_ subscription: Subscription) async {
    if let running = checks[subscription], running.generation == generation { await running.task.value }
    await check(subscription).value
  }

  /// App quit: stops every running check (its process group is killed) and drops its answer.
  public func stop() {
    generation += 1
    for check in checks.values { check.task.cancel() }
  }

  /// Starts a check for `subscription`, or returns the one running. A stopped check may still be
  /// dying: a new one waits for it, so two never run at once. Nothing starts in a snapshot run or for
  /// an account with no probe.
  private func check(_ subscription: Subscription) -> Task<Void, Never> {
    guard runsChecks, let probe = probes.first(where: { $0.subscription == subscription }) else {
      return Task {}
    }
    let previous = checks[subscription]
    if let previous, previous.generation == generation { return previous.task }
    let generation = generation
    let runner = runner
    let task = Task { [weak self] in
      await previous?.task.value
      // Stopped again while it waited its turn: it never starts.
      guard self?.generation == generation else { return }
      let signal = await probe.check(using: runner)
      self?.finish(subscription, signal, generation: generation)
    }
    checks[subscription] = Check(task: task, generation: generation)
    return task
  }

  private func finish(_ subscription: Subscription, _ signal: SignInSignal, generation: Int) {
    guard generation == self.generation else { return }
    checks[subscription] = nil
    answers[subscription] = Answer(signal: signal, at: now())
  }
}
