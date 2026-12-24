import Darwin
import Foundation

/// Test hygiene: SIGKILL every fixture process this test process still has running — each direct
/// child, and the process group of each one that leads its own group (a PTY child after `setsid`). A
/// child can still be between fork and `setsid` (start() no longer waits for exec), so every direct
/// child counts, not only session leaders. A failed or stuck teardown once left `trap '' TERM HUP INT`
/// loops running after the suite. Call it from `tearDown`, which runs even when the test failed.
enum FixtureSessionReaper {
  static func killLeftoverSessions() {
    let me = getpid()
    for pid in allPIDs() where parentPID(of: pid) == me {
      if getpgid(pid) == pid { killpg(pid, SIGKILL) }
      kill(pid, SIGKILL)
    }
  }

  private static func allPIDs() -> [pid_t] {
    let allPidsSelector = UInt32(1)  // PROC_ALL_PIDS
    let neededBytes = proc_listpids(allPidsSelector, 0, nil, 0)
    guard neededBytes > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(neededBytes) / MemoryLayout<pid_t>.size + 16)
    let writtenBytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(allPidsSelector, 0, raw.baseAddress, Int32(raw.count))
    }
    guard writtenBytes > 0 else { return [] }
    return pids.prefix(Int(writtenBytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
  }

  private static func parentPID(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(bitPattern: info.pbi_ppid)
  }
}
