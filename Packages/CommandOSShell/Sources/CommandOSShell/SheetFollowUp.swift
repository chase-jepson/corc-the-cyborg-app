import Foundation

/// One showing of a sheet: a new one each time a sheet is presented, never the one that is showing as it
/// updates (a sheet that follows its agent to a successor's pane keeps its showing).
public struct SheetPresentation: Equatable, Sendable {
  fileprivate let number: Int
}

/// What a sheet leaves for after it has closed (review-hres SH2): a sign-in or a NEW agent's start, run at
/// the sheet's onDismiss, so nothing it brings up comes while the sheet animates out. It is tied to the
/// showing that left it (review-hres LO4): it runs only at that showing's dismissal, and a new showing drops
/// it. So a dismissal callback SwiftUI skipped, or one that comes late, never fires it at another sheet's
/// close as a surprise start.
public struct SheetFollowUp<Action> {
  private var shown = 0
  private var pending: (presentation: SheetPresentation, action: Action)?

  public init() {}

  /// A new sheet shows: what an earlier one left goes.
  public mutating func presented() -> SheetPresentation {
    shown += 1
    pending = nil
    return SheetPresentation(number: shown)
  }

  /// `presentation`'s sheet closes, and leaves `action` for after its dismissal.
  public mutating func leave(_ action: Action, by presentation: SheetPresentation) {
    pending = (presentation, action)
  }

  /// `presentation`'s sheet has closed (its onDismiss): the action it left, once. nil for any other showing's
  /// dismissal.
  public mutating func dismissed(_ presentation: SheetPresentation) -> Action? {
    guard let left = pending, left.presentation == presentation else { return nil }
    pending = nil
    return left.action
  }
}
