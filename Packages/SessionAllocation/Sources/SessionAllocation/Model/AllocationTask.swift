import Foundation

/// A unit of work to place on a subscription. `currentAssignment` marks work already running on a
/// subscription (the never-interrupt input); `manualOverride` is the owner forcing a resource (AP-4).
public struct AllocationTask: Sendable, Equatable {
  public let id: UUID
  public let role: String
  /// Non-nil = an active session already placed here; the allocator must not interrupt it if eligible.
  public let currentAssignment: Subscription?
  /// Owner override (AP-4). Honored if eligible; if set-but-ineligible the plan is refused, not
  /// silently rerouted.
  public let manualOverride: Subscription?
  /// A model the task requires, if any (gates per-model exhaustion).
  public let requiredModel: String?

  public init(
    id: UUID = UUID(),
    role: String,
    currentAssignment: Subscription? = nil,
    manualOverride: Subscription? = nil,
    requiredModel: String? = nil
  ) {
    self.id = id
    self.role = role
    self.currentAssignment = currentAssignment
    self.manualOverride = manualOverride
    self.requiredModel = requiredModel
  }
}
