import Foundation

/// Why a subscription cannot take work right now (used in rationale + failover reason strings).
public enum Ineligibility: String, Sendable, Equatable {
  case noFacts
  case excluded
  case unknownFreshness
  case fiveHourExhausted
  case weeklyExhausted
  case modelExhausted
}

/// A visible identity change (AP-8): an active lane moved off an ineligible resource. Never silent.
public struct FailoverInfo: Sendable, Equatable {
  public let from: Subscription
  public let to: Subscription
  public let reason: Ineligibility

  public init(from: Subscription, to: Subscription, reason: Ineligibility) {
    self.from = from
    self.to = to
    self.reason = reason
  }
}

/// A chosen placement, with a human-readable rationale (AP-4 "explains the decision"). A non-nil
/// `failover` means the identity changed and why — surfaced, never hidden.
public struct AllocationDecision: Sendable, Equatable {
  public let subscription: Subscription
  public let model: String?
  public let rationale: String
  public let failover: FailoverInfo?

  public init(subscription: Subscription, model: String?, rationale: String, failover: FailoverInfo? = nil) {
    self.subscription = subscription
    self.model = model
    self.rationale = rationale
    self.failover = failover
  }
}

/// The allocator's answer: a placement, or a refusal when no permitted allocation exists (AP-4).
public enum AllocationOutcome: Sendable, Equatable {
  case allocated(AllocationDecision)
  case refused(reason: String)
}

/// The pure allocation decision (AP-4 smart allocation + AP-8 cross-provider failover). Given a task
/// and the current quota facts, it selects only an eligible resource, explains the choice, honors a
/// manual override, never interrupts a healthy active session, fails over visibly, and refuses when
/// nothing is permitted. No I/O, no live polling — facts are supplied by the caller.
public struct Allocator: Sendable {
  private let policy: AllocationPolicy

  public init(policy: AllocationPolicy = AllocationPolicy()) {
    self.policy = policy
  }

  public func allocate(task: AllocationTask, facts: [QuotaFacts]) -> AllocationOutcome {
    let bySub = Dictionary(facts.map { ($0.subscription, $0) }, uniquingKeysWith: { first, _ in first })
    let universe = facts.map(\.subscription)

    // 1. Manual override (AP-4): honored if eligible, else refused — never silently rerouted.
    if let override = task.manualOverride {
      if let why = ineligibility(of: override, task: task, bySub: bySub) {
        return .refused(reason: "manual override \(override.label) is not eligible (\(why.rawValue))")
      }
      return .allocated(AllocationDecision(
        subscription: override, model: task.requiredModel,
        rationale: "manual override: \(override.label)"))
    }

    // 2. Never interrupt a healthy active session (AP-8); fail over visibly if it became ineligible.
    if let current = task.currentAssignment {
      if policy.neverInterruptActive, ineligibility(of: current, task: task, bySub: bySub) == nil {
        return .allocated(AllocationDecision(
          subscription: current, model: task.requiredModel,
          rationale: "keep active session on \(current.label) (never interrupt)"))
      }
      if let why = ineligibility(of: current, task: task, bySub: bySub) {
        let candidates = universe.filter { $0 != current }
        guard let fallback = bestEligible(preferring: preferredProvider(bySub: bySub, task: task),
                                          among: candidates, task: task, bySub: bySub) else {
          return .refused(reason: "no eligible fallback for failover from \(current.label) (\(why.rawValue))")
        }
        return .allocated(AllocationDecision(
          subscription: fallback, model: task.requiredModel,
          rationale: "failover from \(current.label) to \(fallback.label) (\(why.rawValue))",
          failover: FailoverInfo(from: current, to: fallback, reason: why)))
      }
    }

    // 3. New work: Claude-preserve default (AP-4).
    let preferred = preferredProvider(bySub: bySub, task: task)
    guard let pick = bestEligible(preferring: preferred, among: universe, task: task, bySub: bySub) else {
      return .refused(reason: "no eligible subscription for \(task.role)")
    }
    let note = pick.provider == preferred
      ? "preferred provider \(preferred.rawValue)"
      : "fallback to \(pick.provider.rawValue) (no eligible \(preferred.rawValue))"
    return .allocated(AllocationDecision(
      subscription: pick, model: task.requiredModel,
      rationale: "new work -> \(pick.label): \(note)"))
  }

  // MARK: Eligibility

  /// `nil` iff the subscription can take this task now.
  private func ineligibility(of sub: Subscription, task: AllocationTask, bySub: [Subscription: QuotaFacts]) -> Ineligibility? {
    if policy.excluded.contains(sub) { return .excluded }
    guard let f = bySub[sub] else { return .noFacts }
    if f.freshness == .unknown { return .unknownFreshness }   // fail closed on unreadable quota
    if f.fiveHourFraction >= 1.0 { return .fiveHourExhausted }
    if f.weeklyFraction >= 1.0 { return .weeklyExhausted }
    if let model = task.requiredModel, let mf = f.perModelFraction[model], mf >= 1.0 { return .modelExhausted }
    return nil
  }

  // MARK: Provider preference (Claude-preserve)

  /// Prefer Claude only while some eligible Claude subscription still has 5-hour headroom below the
  /// preserve threshold; otherwise prefer Codex.
  private func preferredProvider(bySub: [Subscription: QuotaFacts], task: AllocationTask) -> Provider {
    let claudeHasHeadroom = bySub.values.contains { facts in
      facts.subscription.provider == .claude
        && ineligibility(of: facts.subscription, task: task, bySub: bySub) == nil
        && facts.fiveHourFraction < policy.claudeFiveHourPreserveThreshold
    }
    return claudeHasHeadroom ? .claude : .codex
  }

  /// The best eligible subscription: preferred provider first, then most 5-hour headroom, then
  /// personal before work. `nil` if none is eligible.
  private func bestEligible(
    preferring provider: Provider, among subs: [Subscription],
    task: AllocationTask, bySub: [Subscription: QuotaFacts]
  ) -> Subscription? {
    let eligible = subs.filter { ineligibility(of: $0, task: task, bySub: bySub) == nil }
    func rank(_ s: Subscription) -> (Int, Double, Int) {
      let providerRank = s.provider == provider ? 0 : 1
      let headroom = bySub[s]?.fiveHourFraction ?? 1.0
      let workspaceRank = s.workspace == .personal ? 0 : 1
      return (providerRank, headroom, workspaceRank)
    }
    return eligible.min { rank($0) < rank($1) }
  }
}
