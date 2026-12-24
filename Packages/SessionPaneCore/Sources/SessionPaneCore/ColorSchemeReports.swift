import Foundation

/// A pane's "asked for color-scheme reports" state, written by the registry's drain thread (from
/// `ColorSchemeReportMode`) and read when a theme switch sends reports. It also notes WHICH program
/// asked — the terminal's foreground process group when the `?2031h` arrived — so a report never
/// reaches a shell whose program asked and then exited without `?2031l` (review round 2, LOW 3).
final class ColorSchemeReports: @unchecked Sendable {
  private let lock = NSLock()
  private var enabled = false
  private var enablerGroup: pid_t?
  private var seenEnables = 0

  var isEnabled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return enabled
  }

  /// Takes the scanner's state after a frame. A new `?2031h` (the count moved) notes the foreground
  /// group at that moment; `?2031l` or a reset forgets it.
  func update(isEnabled: Bool, enableCount: Int, foregroundGroup: () -> pid_t?) {
    lock.lock()
    defer { lock.unlock() }
    guard isEnabled else {
      enabled = false
      enablerGroup = nil
      seenEnables = enableCount
      return
    }
    guard enableCount != seenEnables else { return }
    seenEnables = enableCount
    enabled = true
    enablerGroup = foregroundGroup()
  }

  /// True only while the program that asked is still the one in the foreground. A program that is
  /// suspended or has exited gets nothing (and one that comes back to the foreground gets reports again).
  func shouldReport(foregroundGroup: pid_t?) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard enabled, let enablerGroup else { return false }
    return foregroundGroup == enablerGroup
  }
}
