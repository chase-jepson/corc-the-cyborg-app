import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Shared values for the failover tests (core-three F5).
enum FailoverFixtures {
  /// 2027-01-15 08:00 UTC.
  static let now = Date(timeIntervalSince1970: 1_800_000_000)
  /// The monotonic clock at `now`.
  static let uptime: TimeInterval = 1_000
  static let timeText = LimitTimeText(locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(identifier: "UTC")!)

  static let models = FailoverModelMapping(
    claude: ProviderModelDefaults(settingsDefault: "opus", builtInDefault: "opus"),
    codex: ProviderModelDefaults(settingsDefault: "gpt-6-sol", builtInDefault: "gpt-6-sol"))

  /// An exact reading at `fiveHour` and `weekly` used, taken at `observedAt`.
  static func quota(
    _ subscription: Subscription, fiveHour: Double = 0.1, weekly: Double = 0.2, observedAt: Date = now
  ) -> LaunchQuota {
    LaunchQuota(
      facts: QuotaFacts(
        subscription: subscription, fiveHourFraction: fiveHour, weeklyFraction: weekly, freshness: .exact,
        observedAt: observedAt),
      hasFiveHourWindow: true, hasWeeklyWindow: true)
  }

  static func target(_ subscription: Subscription, name: String, model: String = "opus") -> FailoverTarget {
    FailoverTarget(subscription: subscription, name: name, model: model, reason: "\(name) has room")
  }

  static func move(
    _ agent: AgentID = AgentID(), to target: FailoverTarget, isAutomatic: Bool = false, checksRoom: Bool = true,
    cause: FailoverCause = .limit(subject: "Claude", window: .fiveHour), name: String = "claude·personal·opus 1"
  ) -> FailoverMove {
    FailoverMove(
      agent: agent, pane: UUID(), from: .claudePersonal, target: target, handoff: .commandOSBuilt, cause: cause,
      isAutomatic: isAutomatic, checksRoom: checksRoom, predecessorName: name)
  }

  /// A lineage folded from `events`, each `at` seconds after `now`.
  static func lineage(_ events: [(TimeInterval, LineageChange)]) throws -> AgentLineage {
    try events.reduce(AgentLineage.empty) { lineage, event in
      try lineage.applying(LineageEvent(at: now.addingTimeInterval(event.0), change: event.1))
    }
  }

  static func start(_ raw: UInt64, _ reason: GenerationReason, _ account: Subscription = .claudePersonal) throws
    -> LineageChange
  {
    .generationStarted(
      GenerationStart(
        generation: try XCTUnwrap(Generation(rawValue: raw)), reason: reason, account: account, model: "opus",
        conversation: try conversation(raw)))
  }

  static func conversation(_ raw: UInt64) throws -> ConversationID {
    try XCTUnwrap(ConversationID("conv-\(raw)"))
  }

  /// The won cutover from `from` to `to`.
  static func cutover(_ from: UInt64, _ to: UInt64) throws -> LineageChange {
    .cutoverWon(from: try generation(from), to: try generation(to), conversation: try conversation(to))
  }

  static func generation(_ raw: UInt64) throws -> Generation {
    try XCTUnwrap(Generation(rawValue: raw))
  }
}
