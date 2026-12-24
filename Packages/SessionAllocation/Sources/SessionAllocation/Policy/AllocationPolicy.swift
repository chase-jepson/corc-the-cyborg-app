import Foundation

/// Owner-configurable allocation policy (AP-4). The defaults encode the reviewed rule (command-orc,
/// pending Chase's final tuning): preserve Claude's 5-hour window — new Claude work is eligible only
/// while Claude's 5-hour consumption is below `claudeFiveHourPreserveThreshold`; past it, new work
/// prefers Codex. An active session is never interrupted. Exhaustion fails over visibly (AP-8).
public struct AllocationPolicy: Sendable, Equatable {
  /// New Claude work is preferred only while a Claude subscription's 5-hour consumption is BELOW this.
  /// Default 0.50 (preserve half the Claude window for work already in flight / bursts).
  public let claudeFiveHourPreserveThreshold: Double
  /// Subscriptions the owner has excluded from automation (AP-4 automation exclusions).
  public let excluded: Set<Subscription>
  /// Whether an active session is protected from being moved when still eligible (AP-8 never-interrupt).
  public let neverInterruptActive: Bool

  public init(
    claudeFiveHourPreserveThreshold: Double = 0.50,
    excluded: Set<Subscription> = [],
    neverInterruptActive: Bool = true
  ) {
    self.claudeFiveHourPreserveThreshold = claudeFiveHourPreserveThreshold
    self.excluded = excluded
    self.neverInterruptActive = neverInterruptActive
  }
}
