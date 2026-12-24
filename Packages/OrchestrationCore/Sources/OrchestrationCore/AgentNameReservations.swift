import Foundation
import SessionAllocation

/// Picks an agent's number (`AgentName`) and holds it until the agent is in the grid, under one lock
/// (review 2026-09-30): two launches of one kind at once could both read the grid before either agent
/// was in it, and both take the same number.
public final class AgentNameReservations: @unchecked Sendable {
  /// Agents that share numbers: one account and model in one project.
  public struct Kind: Hashable, Sendable {
    public let projectID: String
    public let subscription: Subscription
    public let model: String

    public init(projectID: String, subscription: Subscription, model: String) {
      self.projectID = projectID
      self.subscription = subscription
      self.model = model
    }
  }

  private struct Reservation {
    let kind: Kind
    let ordinal: Int
  }

  private let lock = NSLock()
  private var reservations: [UUID: Reservation] = [:]

  public init() {}

  /// Launch `id` takes `preferred` while free, else the lowest free number, and holds it until
  /// `release`. `taken`: the numbers agents already in the grids hold — read under the lock.
  public func reserve(_ id: UUID, kind: Kind, preferred: Int?, taken: () -> Set<Int>) -> Int {
    lock.lock()
    defer { lock.unlock() }
    let held = Set(reservations.values.filter { $0.kind == kind }.map(\.ordinal))
    let ordinal = AgentName.ordinal(preferred: preferred, taken: taken().union(held))
    reservations[id] = Reservation(kind: kind, ordinal: ordinal)
    return ordinal
  }

  /// Launch `id` is in the grid (its number now counts there), or it failed.
  public func release(_ id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    reservations[id] = nil
  }
}
