import Foundation

/// The limit watch's hold on one pane's `.limit` slot (core-three F4, review-f4). The slot is shared:
/// the grid's Do Nothing clears it, and F5's offers near a limit publish into it. So the watch publishes
/// only its own banner, sees when the board no longer holds it, and never clears a banner it did not
/// publish.
public struct LimitBannerSlot: Sendable, Equatable {
  /// What the App does to the board.
  public enum Operation: Sendable, Equatable {
    case none
    case publish(PaneAutomationBanner)
    case clear
  }

  /// The banner this slot published that the board still holds, as far as the slot last looked.
  public private(set) var shown: PaneAutomationBanner?

  public init() {}

  /// Looks at `pane`'s `.limit` banner on `board` now. True when the one this slot published is gone —
  /// dismissed, or replaced by another service's: it no longer counts as shown.
  public mutating func noteBoard(_ board: PaneAutomationBoardState, pane: UUID, at now: Date) -> Bool {
    guard let shown else { return false }
    let onBoard = board.banners(for: pane, at: now).first { $0.source == .limit }
    guard onBoard != shown else { return false }
    self.shown = nil
    return true
  }

  /// The board operation for the watch's answer: a banner not already shown is published; a clear
  /// clears only a banner this slot shows.
  public mutating func applying(_ change: LimitWatchEffects.BannerChange) -> Operation {
    switch change {
    case .unchanged:
      return .none
    case .clear:
      guard shown != nil else { return .none }
      shown = nil
      return .clear
    case .show(let banner):
      guard banner != shown else { return .none }
      shown = banner
      return .publish(banner)
    }
  }
}
