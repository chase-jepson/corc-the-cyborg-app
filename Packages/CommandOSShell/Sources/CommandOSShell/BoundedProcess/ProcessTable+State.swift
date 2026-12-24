import Darwin
import Foundation

/// lane-mark16 item 2: lane-mark15's reads of each process's pipe and socket ends served only the freeze of a CLI held for `git`, which is gone (a held CLI is never stopped).
/// What stays reads one process's state.
extension ProcessTable {
  /// The parent of `pid` now (`pbi_ppid`); nil when it can't be read.
  public static func parent(of pid: Int32) -> Int32? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return nil }
    return Int32(bitPattern: info.pbi_ppid)
  }

  /// Whether `pid` is stopped now (SIGSTOP; `pbi_status` SSTOP).
  public static func isStopped(_ pid: Int32) -> Bool {
    guard pid > 0 else { return false }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    return info.pbi_status == UInt32(SSTOP)
  }
}
