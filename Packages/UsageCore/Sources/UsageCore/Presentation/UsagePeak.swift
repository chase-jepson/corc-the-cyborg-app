import Foundation

/// The fullest window across the accounts, with the account it belongs to — what the toolbar's
/// usage button shows ("61%").
public struct UsagePeak: Sendable, Equatable {
  /// "Claude · Personal".
  public let accountTitle: String
  public let cell: UsageWindowCell
}

extension UsageSectionModel {
  /// The fullest current window across the accounts; on a tie, the first account's. Stale numbers
  /// never count (they are shown greyed, never styled as current). nil while usage is off, with no
  /// accounts, or with no current numbers.
  public var peak: UsagePeak? {
    guard case .rows(let rows) = content else { return nil }
    var best: UsagePeak?
    for row in rows where !row.isStale {
      guard case .windows(let cells) = row.content else { continue }
      for cell in cells where cell.fraction > (best?.cell.fraction ?? -1) {
        best = UsagePeak(accountTitle: row.title, cell: cell)
      }
    }
    return best
  }
}
