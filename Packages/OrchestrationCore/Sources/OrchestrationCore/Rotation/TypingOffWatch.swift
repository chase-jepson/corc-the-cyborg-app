import Foundation

/// The panes whose typing went off since the last tick, each told once (CX8e). With the toggle off the rotation service observes nothing, so the coordinator hears of it only this way: what waited
/// to start must not fire when the toggle comes back. Only panes still listed are kept, so the list can't grow, and a pane that comes back on can go off again.
public struct TypingOffWatch: Sendable, Equatable {
  private var off: Set<UUID> = []

  public init() {}

  /// `now`: the panes with typing off this tick. Returns those that weren't off at the last one.
  public mutating func update(off now: Set<UUID>) -> Set<UUID> {
    let wentOff = now.subtracting(off)
    off = now
    return wentOff
  }
}
