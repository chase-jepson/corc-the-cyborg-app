import Foundation

/// One usage window of one account, named by its reset. "Once per window" keys on it. The account is
/// part of the key: a session that moved to another account starts with none of its windows handled.
public struct UsageWindowKey: Codable, Sendable, Hashable {
  public let subscription: Subscription
  public let window: UsageLimitWindow
  /// nil when the reading gives no reset for the window (a model bucket).
  public let resetsAt: Date?

  public init(subscription: Subscription, window: UsageLimitWindow, resetsAt: Date?) {
    self.subscription = subscription
    self.window = window
    self.resetsAt = resetsAt
  }

  /// Two readings of one window. A provider may report a reset a few seconds apart from one reading to
  /// the next, so resets this close are one window (the shortest window is 5 hours).
  public func isSameWindow(as other: UsageWindowKey) -> Bool {
    guard subscription == other.subscription, window == other.window else { return false }
    switch (resetsAt, other.resetsAt) {
    case (nil, nil): return true
    case (let lhs?, let rhs?): return abs(lhs.timeIntervalSince(rhs)) <= Self.resetTolerance
    default: return false
    }
  }

  /// A differently labelled numeric Codex reset is still spent if one report left its window unknown.
  /// Only the Continue decision uses this comparison; two explicitly named windows remain distinct.
  public func isSameUnlabelledCodexReset(as other: UsageWindowKey) -> Bool {
    guard subscription == other.subscription, subscription.provider == .codex, window != other.window,
      window == .unknown || other.window == .unknown, let lhs = resetsAt, let rhs = other.resetsAt
    else { return false }
    return abs(lhs.timeIntervalSince(rhs)) <= Self.resetTolerance
  }

  static let resetTolerance: TimeInterval = 30 * 60
}

/// The windows an agent was already asked about (or handed off for), so the rule asks once per window
/// and Not Now holds for the window (plan S4 #3). One per agent; the caller keeps the value.
public struct PreemptiveHistory: Sendable, Equatable {
  public private(set) var handled: [UsageWindowKey]

  public init() {
    handled = []
  }

  /// Record the windows a banner or a move was about. Not Now needs no other call: the window is
  /// already recorded when the offer shows.
  public func recording(_ trigger: PreemptiveTrigger) -> PreemptiveHistory {
    var next = self
    next.handled += trigger.windows.filter { !contains($0) }
    return next
  }

  func contains(_ key: UsageWindowKey) -> Bool {
    handled.contains { $0.isSameWindow(as: key) }
  }

  /// Drops windows that ended: a reset in the past, or a window with no reset time that now reads
  /// below its line (its next crossing is a new window).
  func pruned(tripped: [UsageWindowKey], now: Date) -> PreemptiveHistory {
    var next = self
    next.handled = handled.filter { key in
      guard let reset = key.resetsAt else { return tripped.contains { $0.isSameWindow(as: key) } }
      return reset > now
    }
    return next
  }
}

/// Early-handoff lines, as consumed fractions 0…1: at or above any one trips the rule.
public struct PreemptiveThresholds: Sendable, Equatable {
  public let fiveHour: Double
  public let weekly: Double
  public let modelBucket: Double

  public init(
    fiveHour: Double = LimitDefaults.preemptFiveHour, weekly: Double = LimitDefaults.preemptWeekly,
    modelBucket: Double = LimitDefaults.preemptModelBucket
  ) {
    self.fiveHour = fiveHour
    self.weekly = weekly
    self.modelBucket = modelBucket
  }
}

/// The windows of one account past their early-handoff line that were not asked about yet.
public struct PreemptiveTrigger: Sendable, Equatable {
  /// "Claude", or "Claude Work" when this Mac has two Claude accounts.
  public let subject: String
  /// The first one is the one the banner names.
  public let windows: [UsageWindowKey]
  /// The first window's use, as a whole percent.
  public let percent: Int

  /// The rotation reason: "Claude 5-hour usage 91%".
  public var reason: String {
    "\(subject) \(label) usage \(percent)%"
  }

  var label: String { windows.first?.window.label ?? UsageLimitWindow.unknown.label }
}

/// An early handoff to show or start.
public struct PreemptiveOffer: Sendable, Equatable {
  public let trigger: PreemptiveTrigger
  public let target: FailoverTarget
  /// The agent can still run a turn before its limit, so it writes its own handoff.
  public let handoff: MoveHandoff
  /// Why an automatic handoff became an offer (A15), else nil.
  public let note: String?
}

/// Why the rule stays quiet.
public enum PreemptiveQuiet: Sendable, Equatable {
  case off
  /// The session already hit its limit: `LimitResponder` owns it, and A1 holds every write.
  case limitBlocked
  /// P3-Q5: no early handoff without usage; Corc never turns usage on by itself.
  case usageOff
  /// Only an exact reading moves a session.
  case noExactUsage
  case belowThresholds
}

public enum PreemptiveVerdict: Sendable, Equatable {
  case quiet(PreemptiveQuiet)
  /// Every window past its line was asked about already, or the owner said Not Now.
  case handled
  /// Past a line, but no account has room: nothing to offer. A later limit hit goes to `LimitResponder`.
  case noTarget(PreemptiveTrigger, refusals: [String])
  /// Banner with Hand Off Now · Not Now. Nothing moves until the owner clicks.
  case offer(PreemptiveOffer)
  /// Rotation pending, reason usage: the session moves at its next pause unless the owner says Not Now.
  case handOffAtNextPause(PreemptiveOffer)
}

/// The rule's answer, plus the history with ended windows dropped. The caller keeps `history`, and
/// records the trigger in it when it shows the offer or starts the move.
public struct PreemptiveEvaluation: Sendable, Equatable {
  public let verdict: PreemptiveVerdict
  public let history: PreemptiveHistory
}

/// Hand a session off before it runs out, while the agent can still write a good handoff (plan §6,
/// S4 #3): its account at 5-hour ≥ 90 %, weekly ≥ 95 % or its model's bucket ≥ 95 %, from an exact
/// reading, with a target that has room. Once per window per agent. Offer mode (the default, PF2)
/// shows a button; automatic mode moves at the next pause, within `MoveBudget` (A15).
public struct PreemptiveHandoffRule: Sendable {
  public let mode: PreemptiveHandoffMode
  public let thresholds: PreemptiveThresholds

  public init(mode: PreemptiveHandoffMode = LimitDefaults.preemptiveMode, thresholds: PreemptiveThresholds = .init()) {
    self.mode = mode
    self.thresholds = thresholds
  }

  public func evaluate(
    session: Subscription, sessionModel: String, quota: LaunchQuota?, isUsageOn: Bool, isLimitBlocked: Bool,
    target: FailoverTargetChoice, automaticMove: MoveAllowance, accounts: [Subscription],
    history: PreemptiveHistory, now: Date
  ) -> PreemptiveEvaluation {
    func quiet(_ why: PreemptiveQuiet) -> PreemptiveEvaluation {
      PreemptiveEvaluation(verdict: .quiet(why), history: history)
    }
    guard mode != .off else { return quiet(.off) }
    guard !isLimitBlocked else { return quiet(.limitBlocked) }
    guard isUsageOn else { return quiet(.usageOff) }
    guard let exact = ExactQuota(quota) else { return quiet(.noExactUsage) }
    let tripped = trippedWindows(exact, session: session, sessionModel: sessionModel, now: now)
    let kept = history.pruned(tripped: tripped.map(\.key), now: now)
    guard !tripped.isEmpty else { return PreemptiveEvaluation(verdict: .quiet(.belowThresholds), history: kept) }
    let fresh = tripped.filter { !kept.contains($0.key) }
    guard let first = fresh.first else { return PreemptiveEvaluation(verdict: .handled, history: kept) }
    let trigger = PreemptiveTrigger(
      subject: AccountName.of(session, among: accounts), windows: fresh.map(\.key),
      percent: UsagePercent.whole(first.used))
    guard let picked = target.target else {
      return PreemptiveEvaluation(verdict: .noTarget(trigger, refusals: target.refusalLines), history: kept)
    }
    return PreemptiveEvaluation(verdict: verdict(trigger, picked, automaticMove), history: kept)
  }

  private func verdict(
    _ trigger: PreemptiveTrigger, _ target: FailoverTarget, _ automaticMove: MoveAllowance
  ) -> PreemptiveVerdict {
    let offer = PreemptiveOffer(trigger: trigger, target: target, handoff: .agentWritten, note: nil)
    guard mode == .automatic else { return .offer(offer) }
    switch automaticMove {
    case .allowed:
      return .handOffAtNextPause(offer)
    case .refused(let refusal):
      return .offer(PreemptiveOffer(trigger: trigger, target: target, handoff: .agentWritten, note: refusal.text))
    }
  }

  /// The windows at or past their line, in banner order: 5-hour, weekly, the model's bucket. A window
  /// whose reset already passed is over: its number says nothing about the window running now.
  private func trippedWindows(
    _ exact: ExactQuota, session: Subscription, sessionModel: String, now: Date
  ) -> [(key: UsageWindowKey, used: Double)] {
    func key(_ window: UsageLimitWindow) -> UsageWindowKey {
      UsageWindowKey(subscription: session, window: window, resetsAt: exact.resetsAt(window))
    }
    var windows: [(key: UsageWindowKey, used: Double)] = []
    if let fiveHour = exact.fiveHour { windows.append((key(.fiveHour), fiveHour)) }
    windows.append((key(.weekly), exact.weekly))
    if let bucket = exact.bucket(for: sessionModel) { windows.append((key(.modelBucket(bucket.name)), bucket.used)) }
    return windows.filter { window in
      window.used >= line(for: window.key.window) && (window.key.resetsAt.map { $0 > now } ?? true)
    }
  }

  private func line(for window: UsageLimitWindow) -> Double {
    switch window {
    case .fiveHour: thresholds.fiveHour
    case .weekly: thresholds.weekly
    case .modelBucket, .unknown: thresholds.modelBucket
    }
  }
}

extension PreemptiveOffer {
  /// Offer (plan §6; buttons Hand Off to Codex Now · Not Now): "Claude is near its 5-hour limit."
  /// Automatic: "Claude is near its 5-hour limit — handing off to Codex at the next pause."
  public func bannerText(isAutomatic: Bool) -> String {
    let near = "\(trigger.subject) is near its \(trigger.label) limit"
    let sentence = isAutomatic ? "\(near) — handing off to \(target.name) at the next pause." : "\(near)."
    return note.map { "\(sentence) \($0)" } ?? sentence
  }
}
