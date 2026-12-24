import Foundation

/// Integer math on numbers read from CLI files and the spool that never traps (B10). A result too
/// large for an Int, of either sign, reads as absent (nil): never a crash of the whole app, and never
/// a clamped number that looks real.
enum CheckedNumber {
  /// The sum of `parts`, or nil when it does not fit an Int.
  static func sum(_ parts: [Int]) -> Int? {
    var total = 0
    for part in parts {
      let (next, overflowed) = total.addingReportingOverflow(part)
      guard !overflowed else { return nil }
      total = next
    }
    return total
  }

  /// Whole minutes in `seconds` (cut toward zero), or nil when that is not finite or does not fit an
  /// Int.
  static func wholeMinutes(_ seconds: TimeInterval) -> Int? {
    Int(exactly: (seconds / 60).rounded(.towardZero))
  }
}
