import Foundation
@testable import SessionAllocation

/// Shared builders for the limit and failover tests. Fixed times only: no test reads the real clock.
enum LimitFixtures {
  static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  static let twoAccounts: [Subscription] = [.claudePersonal, .codexPersonal]
  static let fourAccounts: [Subscription] = [.claudePersonal, .claudeWork, .codexPersonal, .codexWork]

  /// One account's reading. `fiveHour` nil = the plan has no 5-hour window; `weekly` nil = no weekly
  /// window (an unusable reading).
  static func quota(
    _ sub: Subscription, fiveHour: Double? = 0.10, weekly: Double? = 0.20, perModel: [String: Double] = [:],
    freshness: QuotaFreshness = .exact, observedAt: Date = t0, fiveHourReset: Date? = nil,
    weeklyReset: Date? = nil
  ) -> LaunchQuota {
    let facts = QuotaFacts(
      subscription: sub, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly ?? 0, perModelFraction: perModel,
      resets: QuotaResets(fiveHourReset: fiveHourReset, weeklyReset: weeklyReset), freshness: freshness,
      observedAt: observedAt)
    return LaunchQuota(facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: weekly != nil)
  }

  static let models = FailoverModelMapping(
    claude: ProviderModelDefaults(settingsDefault: "opus", builtInDefault: "opus"),
    codex: ProviderModelDefaults(settingsDefault: "gpt-6-sol", builtInDefault: "gpt-6-sol"))

  /// Codex with both switches on: `codexWritesEnabled` and the limit continue's own (CX5, A2).
  static let codexTyping = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)

  static func target(
    _ sub: Subscription = .codexPersonal, name: String = "Codex", model: String = "gpt-6-sol"
  ) -> FailoverTarget {
    FailoverTarget(subscription: sub, name: name, model: model, reason: "\(name) has room: 5-hour 10%, weekly 20%")
  }

  static func choice(_ target: FailoverTarget?) -> FailoverTargetChoice {
    FailoverTargetChoice(target: target, assessments: [])
  }

  static func hit(
    _ sub: Subscription = .claudePersonal, window: UsageLimitWindow = .fiveHour, resetsAt: Date? = t0 + 3_600,
    observedAt: Date = t0
  ) -> UsageLimitHit {
    UsageLimitHit(subscription: sub, window: window, resetsAt: resetsAt, observedAt: observedAt)
  }

  /// Stand in for the caller's formatters ("3:10 PM", "Mon Oct 12, 9:00 AM"): seconds after `t0`.
  static func timeText(_ date: Date) -> String {
    "T+\(Int(date.timeIntervalSince(t0)))"
  }

  static func dateText(_ date: Date) -> String {
    "D+\(Int(date.timeIntervalSince(t0)))"
  }
}
