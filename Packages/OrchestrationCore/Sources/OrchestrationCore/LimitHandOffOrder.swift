import Foundation
import SessionRotation

/// Keep working's handoff after the arbiter's limit hit (A16, I20, review-f4 B3, review-f5 S10). A new limit
/// hit tells the agent's arbiter, which rolls back a rotation before its input lock and returns once it has,
/// or says a rotation past it finishes. A handoff of the same pane waits for the hit still running — told in
/// the same update or in an earlier one — and no failover starts past cutover: when the hit says a rotation
/// finishes, the handoff fails with the arbiter's words instead. A hit that has returned holds nothing up.
@MainActor
public final class LimitHandOffOrder {
  /// Each pane's limit hit still running, with its own id: an earlier hit that returns late never takes a
  /// newer one's place away.
  private var running: [UUID: (id: UUID, hit: Task<LimitHitOutcome, Never>)] = [:]

  public init() {}

  /// A new limit hit on `pane`: `limitHit`, the arbiter's, starts now. A handoff asked from here on waits for
  /// it, not for an earlier one.
  public func limitHit(_ pane: UUID, _ limitHit: @escaping @Sendable () async -> LimitHitOutcome) {
    let id = UUID()
    let hit = Task { @MainActor in
      let outcome = await limitHit()
      if running[pane]?.id == id { running[pane] = nil }
      return outcome
    }
    running[pane] = (id, hit)
  }

  /// Keep working's handoff of `pane`: `handOff` now when no limit hit of the pane runs, else once it has
  /// returned; `failed`, with `ArbiterRefusal.rotationFinishing`'s words, when it said a rotation finishes.
  public func handOff(
    _ pane: UUID, _ handOff: @escaping @MainActor () -> Void, failed: @escaping @MainActor (String) -> Void
  ) {
    guard let hit = running[pane]?.hit else { return handOff() }
    Task { @MainActor in
      if await hit.value == .rotationFinishing {
        failed(ArbiterRefusal.rotationFinishing.description)
      } else {
        handOff()
      }
    }
  }
}
