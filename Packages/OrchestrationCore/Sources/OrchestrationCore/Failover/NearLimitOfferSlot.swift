import Foundation

/// Failover's hold on one pane's `.limit` slot for the near-limit offer (core-three F5 #2, review-f4 B8).
///
/// The owner rule of the `.limit` slot: **the limit watch (F4) owns it; the offer is a guest.**
/// - The offer goes in only while the slot is empty, or holds this offer. It never replaces another
///   banner, so F4's `LimitBannerSlot` never reads the offer as a dismissal of its own banner.
/// - Any banner F4 publishes replaces the offer and wins — its limit banner, and its no-button
///   `lastTurnFailed` banner too. The offer never takes the slot back: once gone (replaced, or Not Now)
///   it stays down. The caller offers only what `PreemptiveHandoffRule` answers `.offer` for, and records
///   the window when this slot publishes it, so each window's offer shows at most once.
/// - Failover clears only its own offer, never a banner it did not publish.
public struct NearLimitOfferSlot: Sendable, Equatable {
  /// The offer this slot published that the board still holds, as far as the slot last looked.
  public private(set) var shown: PaneAutomationBanner?

  public init() {}

  /// Looks at `pane`'s `.limit` banner now. True when the offer this slot published is gone — Not Now, or
  /// F4's banner took the slot: it no longer counts as shown.
  public mutating func noteBoard(_ board: PaneAutomationBoardState, pane: UUID, at now: Date) -> Bool {
    guard let shown else { return false }
    guard Self.limitBanner(on: board, pane: pane, at: now) != shown else { return false }
    self.shown = nil
    return true
  }

  /// The board operation that shows `offer` now: none while another banner holds the slot. The caller
  /// records the offer's window only when this publishes, or when the offer already shows.
  public mutating func offering(
    _ offer: PaneAutomationBanner, board: PaneAutomationBoardState, pane: UUID, at now: Date
  ) -> LimitBannerSlot.Operation {
    let current = Self.limitBanner(on: board, pane: pane, at: now)
    guard current == nil || (current == shown && shown != nil) else { return .none }
    guard offer != current else { return .none }
    shown = offer
    return .publish(offer)
  }

  /// The board operation that takes the offer down: a clear only while the slot holds this offer.
  public mutating func withdrawing(board: PaneAutomationBoardState, pane: UUID, at now: Date) -> LimitBannerSlot.Operation {
    guard let shown else { return .none }
    self.shown = nil
    return Self.limitBanner(on: board, pane: pane, at: now) == shown ? .clear : .none
  }

  private static func limitBanner(on board: PaneAutomationBoardState, pane: UUID, at now: Date) -> PaneAutomationBanner? {
    board.banners(for: pane, at: now).first { $0.source == .limit }
  }
}
