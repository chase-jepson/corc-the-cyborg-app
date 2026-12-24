import Foundation

/// P7's question (`WorkspaceOverlap`) as the value a view presents with `presenting:`. Each ask is a new
/// presentation: SwiftUI presents only when `isPresented` turns true, so a question still marked up — one it
/// dropped while a popover or a sheet went away, which no button ever closed — would block every later ask,
/// New Session's too, and Launch would do nothing (review-hres SH2). An ask over one still up takes it down
/// now, and the caller asks again on the next run-loop turn.
public struct SharedFolderQuestion<Start> {
  /// What the question starts once answered; nil while it is down.
  public private(set) var start: Start?

  public init() {}

  /// Puts the question up for `next` and returns true. While one is still up, it takes that one down and
  /// returns false: ask again on the next run-loop turn.
  public mutating func ask(_ next: Start) -> Bool {
    guard start == nil else {
      start = nil
      return false
    }
    start = next
    return true
  }

  /// Answered, cancelled or dismissed.
  public mutating func closed() {
    start = nil
  }
}
