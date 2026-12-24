import Foundation

/// Whether two readings describe the same rate-limit window. The same window's `resets_at` differs
/// by up to ~0.6 s between fetches (S0 finding 3), so exact equality — or rounding, which splits a
/// window whose reset jitters across :30 — would make one window look like two. Windows are hours
/// or days apart, so resets under a minute apart are the same window.
enum ResetTime {
  static let sameWindowTolerance: TimeInterval = 60
  /// A window's anchor stands until this long after its reset (covers the reset-time jitter).
  static let anchorGrace: TimeInterval = 5

  /// Two unknown resets are the same (unknown) window; a known and an unknown one are not.
  static func isSameWindow(_ lhs: Date?, _ rhs: Date?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): true
    case let (lhs?, rhs?): abs(lhs.timeIntervalSince(rhs)) < sameWindowTolerance
    default: false
    }
  }
}
