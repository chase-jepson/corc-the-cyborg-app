import Foundation

/// One account's usage as the limit rules may act on it: an `.exact` reading with a weekly window and
/// only finite numbers. Anything else is no number at all — the rules fail closed (launch advice's
/// rule, `LaunchAdvisor.usedWindows`). A plan with no 5-hour window (Codex Pro) is judged on its
/// weekly window alone: a missing 5-hour window is not "unknown" (gate advisory 13).
struct ExactQuota {
  /// nil = the plan has no 5-hour window.
  let fiveHour: Double?
  let weekly: Double
  let perModel: [String: Double]
  let resets: QuotaResets
  let observedAt: Date

  init?(_ quota: LaunchQuota?) {
    guard let quota, quota.facts.freshness == .exact, quota.hasWeeklyWindow else { return nil }
    let facts = quota.facts
    let numbers = [facts.fiveHourFraction, facts.weeklyFraction] + Array(facts.perModelFraction.values)
    guard numbers.allSatisfy(\.isFinite) else { return nil }
    fiveHour = quota.hasFiveHourWindow ? facts.fiveHourFraction : nil
    weekly = facts.weeklyFraction
    perModel = facts.perModelFraction
    resets = facts.resets
    observedAt = facts.observedAt
  }

  /// The model's own bucket, matched the way launch advice matches it ("opus" for
  /// "claude-opus-5-5"); nil when the reading has none for this model.
  func bucket(for model: String) -> ModelBucketUsage? {
    LaunchAdvisor.modelBucket(for: model, in: perModel)
  }

  /// The consumed fraction of one window; nil when the reading does not have it. `.unknown` reads the
  /// fullest plan window.
  func used(_ window: UsageLimitWindow) -> Double? {
    switch window {
    case .fiveHour: fiveHour
    case .weekly: weekly
    case .modelBucket(let name): perModel[name]
    case .unknown: max(fiveHour ?? 0, weekly)
    }
  }

  /// When one window resets, as the reading says; nil when it does not say.
  func resetsAt(_ window: UsageLimitWindow) -> Date? {
    switch window {
    case .fiveHour: resets.fiveHourReset
    case .weekly: resets.weeklyReset
    case .modelBucket, .unknown: nil
    }
  }
}
