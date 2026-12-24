import CoreGraphics

/// The math behind the workspace's resizable splits: how long the leading pane is for a given total
/// length, so that BOTH panes always get at least their minimum. The panes then lay out inside
/// exactly that length — nothing can draw under a neighbor. Pure, so the rule is unit-tested.
public struct PaneSplit: Sendable, Equatable {
  public var leadingMinimum: CGFloat
  public var trailingMinimum: CGFloat
  /// The divider's own thickness, taken out of the total before the panes share it.
  public var dividerThickness: CGFloat

  public init(leadingMinimum: CGFloat, trailingMinimum: CGFloat, dividerThickness: CGFloat = 1) {
    self.leadingMinimum = leadingMinimum
    self.trailingMinimum = trailingMinimum
    self.dividerThickness = dividerThickness
  }

  /// The smallest total length at which both minimums fit.
  public var minimumTotal: CGFloat {
    leadingMinimum + dividerThickness + trailingMinimum
  }

  /// The leading pane's length for `total`, at `fraction` (0…1) of the space the panes share, moved
  /// only as far as needed to keep both minimums. When the total is too small for both, the
  /// trailing pane gets its minimum first and the leading pane takes what is left (never below 0).
  public func leadingLength(total: CGFloat, fraction: CGFloat) -> CGFloat {
    let available = max(0, total - dividerThickness)
    let wanted = available * min(max(fraction, 0), 1)
    let upper = max(0, available - trailingMinimum)
    return min(max(wanted, leadingMinimum), upper)
  }

  /// The trailing pane's length: whatever the leading pane and divider leave.
  public func trailingLength(total: CGFloat, fraction: CGFloat) -> CGFloat {
    max(0, total - dividerThickness - leadingLength(total: total, fraction: fraction))
  }

  /// The fraction that puts the divider at `leadingLength` (a drag), clamped like `leadingLength`.
  public func fraction(forLeadingLength length: CGFloat, total: CGFloat) -> CGFloat {
    let available = total - dividerThickness
    guard available > 0 else { return 0 }
    return leadingLength(total: total, fraction: length / available) / available
  }
}
