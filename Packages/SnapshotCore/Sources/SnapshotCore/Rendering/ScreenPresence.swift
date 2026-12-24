import CoreGraphics
import Foundation

/// What the window server has on screen, per process. A snapshot run checks its own process all the
/// time and stops at the first window it finds (`Scripts/snapshot.sh` checks from outside too).
public enum ScreenPresence {
  /// How many windows owned by `pid` are on screen right now.
  public static func onScreenWindowCount(pid: pid_t) -> Int {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.filter { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid }.count
  }
}
