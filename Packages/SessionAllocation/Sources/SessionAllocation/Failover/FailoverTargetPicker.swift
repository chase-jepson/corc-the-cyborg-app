import Foundation

/// Why an account cannot take a moved session now (plan S4 #2). Each one has a plain line for the
/// limit banner and the Rotate To picker.
public enum TargetRefusal: Sendable, Equatable {
  case excluded
  /// P3-Q5: Corc never turns usage on by itself.
  case usageOff
  case usageUnknown
  case usageStale
  case fiveHourBusy(percent: Int, needsBelow: Int)
  case weeklyBusy(percent: Int, needsBelow: Int)
  case modelBucketBusy(bucket: String, percent: Int, needsBelow: Int)

  public var text: String {
    switch self {
    case .excluded: "excluded from automation"
    case .usageOff: "usage unknown — turn on usage"
    case .usageUnknown: "usage unknown"
    case .usageStale: "usage is out of date"
    case .fiveHourBusy(let percent, let below): "5-hour usage \(percent)% — needs below \(below)%"
    case .weeklyBusy(let percent, let below): "weekly usage \(percent)% — needs below \(below)%"
    case .modelBucketBusy(let bucket, let percent, let below):
      "\(UsageLimitWindow.modelBucket(bucket).label) usage \(percent)% — needs below \(below)%"
    }
  }
}

/// One account judged as a target for a moved session.
public struct TargetAssessment: Sendable, Equatable {
  public let subscription: Subscription
  /// "Codex", or "Codex Work" when this Mac has two Codex accounts.
  public let name: String
  /// The model the session would run on there (`FailoverModelMapping`).
  public let model: String
  /// nil = the account has room.
  public let refusal: TargetRefusal?

  public var isEligible: Bool { refusal == nil }

  /// "Codex: usage unknown — turn on usage", "Codex (gpt-6-sol): has room".
  public var line: String {
    refusal.map { "\(name): \($0.text)" } ?? "\(name) (\(model)): has room"
  }
}

/// The account a session moves to, with its model and a plain reason (AP-4: the choice explains
/// itself).
public struct FailoverTarget: Sendable, Equatable {
  public let subscription: Subscription
  public let name: String
  public let model: String
  /// "Codex has room: 5-hour 12%, weekly 30%".
  public let reason: String

  public init(subscription: Subscription, name: String, model: String, reason: String) {
    self.subscription = subscription
    self.name = name
    self.model = model
    self.reason = reason
  }
}

/// The picker's answer: the target, if any, and every other account with its reason.
public struct FailoverTargetChoice: Sendable, Equatable {
  public let target: FailoverTarget?
  /// Every account but the blocked one, in the order given.
  public let assessments: [TargetAssessment]

  public init(target: FailoverTarget?, assessments: [TargetAssessment]) {
    self.target = target
    self.assessments = assessments
  }

  /// Nothing has room: the refusal lines, for the banner and the picker.
  public var refusalLines: [String] {
    assessments.filter { !$0.isEligible }.map(\.line)
  }
}

/// Room a target needs, as consumed fractions 0…1: strictly below each.
public struct TargetRoom: Sendable, Equatable {
  public let fiveHourBelow: Double
  public let weeklyBelow: Double
  public let modelBucketBelow: Double

  public init(
    fiveHourBelow: Double = LimitDefaults.targetFiveHourBelow,
    weeklyBelow: Double = LimitDefaults.targetWeeklyBelow,
    modelBucketBelow: Double = LimitDefaults.targetModelBucketBelow
  ) {
    self.fiveHourBelow = fiveHourBelow
    self.weeklyBelow = weeklyBelow
    self.modelBucketBelow = modelBucketBelow
  }
}

/// Picks the account a session moves to when its own is at or near its limit (plan S4 #2). Stricter
/// than `Allocator`'s own eligibility: a target needs an `.exact` reading below `TargetRoom` on every
/// window it has, its model's bucket included. Unknown, stale or off usage is never room. The accounts
/// that pass go through `Allocator` unchanged, so its owner policy (exclusions, Claude-preserve) still
/// ranks them. The blocked account is never a target.
public struct FailoverTargetPicker: Sendable {
  private let policy: AllocationPolicy
  private let room: TargetRoom

  public init(policy: AllocationPolicy = AllocationPolicy(), room: TargetRoom = TargetRoom()) {
    self.policy = policy
    self.room = room
  }

  public func choose(
    from blocked: Subscription, sessionModel: String, accounts: [Subscription],
    quotas: [Subscription: LaunchQuota], isUsageOn: Bool, models: FailoverModelMapping
  ) -> FailoverTargetChoice {
    let assessments = Self.unique(accounts).filter { $0 != blocked }.map { sub in
      let model = models.model(sessionModel: sessionModel, from: blocked.provider, to: sub.provider)
      return TargetAssessment(
        subscription: sub, name: AccountName.of(sub, among: accounts), model: model,
        refusal: refusal(of: sub, model: model, quota: quotas[sub], isUsageOn: isUsageOn))
    }
    let eligible = assessments.filter(\.isEligible)
    let allocator = Allocator(policy: AllocationPolicy(
      claudeFiveHourPreserveThreshold: policy.claudeFiveHourPreserveThreshold,
      excluded: policy.excluded.union([blocked]), neverInterruptActive: policy.neverInterruptActive))
    let outcome = allocator.allocate(
      task: AllocationTask(role: "failover"), facts: eligible.compactMap { quotas[$0.subscription]?.facts })
    guard case .allocated(let decision) = outcome,
      let pick = eligible.first(where: { $0.subscription == decision.subscription }),
      let exact = ExactQuota(quotas[pick.subscription])
    else { return FailoverTargetChoice(target: nil, assessments: assessments) }
    let target = FailoverTarget(
      subscription: pick.subscription, name: pick.name, model: pick.model,
      reason: "\(pick.name) has room: \(Self.roomText(exact))")
    return FailoverTargetChoice(target: target, assessments: assessments)
  }

  // MARK: Eligibility

  private func refusal(of sub: Subscription, model: String, quota: LaunchQuota?, isUsageOn: Bool) -> TargetRefusal? {
    if policy.excluded.contains(sub) { return .excluded }
    guard isUsageOn else { return .usageOff }
    guard let quota else { return .usageUnknown }
    if quota.facts.freshness == .stale { return .usageStale }
    guard let exact = ExactQuota(quota) else { return .usageUnknown }
    if let fiveHour = exact.fiveHour, fiveHour >= room.fiveHourBelow {
      return .fiveHourBusy(percent: UsagePercent.whole(fiveHour), needsBelow: UsagePercent.whole(room.fiveHourBelow))
    }
    if exact.weekly >= room.weeklyBelow {
      return .weeklyBusy(percent: UsagePercent.whole(exact.weekly), needsBelow: UsagePercent.whole(room.weeklyBelow))
    }
    if let bucket = exact.bucket(for: model), bucket.used >= room.modelBucketBelow {
      return .modelBucketBusy(
        bucket: bucket.name, percent: UsagePercent.whole(bucket.used),
        needsBelow: UsagePercent.whole(room.modelBucketBelow))
    }
    return nil
  }

  // MARK: Text

  /// "5-hour 12%, weekly 30%"; a plan with no 5-hour window shows its weekly window only.
  private static func roomText(_ exact: ExactQuota) -> String {
    let fiveHour = exact.fiveHour.map { ["5-hour \(UsagePercent.whole($0))%"] } ?? []
    return (fiveHour + ["weekly \(UsagePercent.whole(exact.weekly))%"]).joined(separator: ", ")
  }

  private static func unique(_ accounts: [Subscription]) -> [Subscription] {
    var seen = Set<Subscription>()
    return accounts.filter { seen.insert($0).inserted }
  }
}
