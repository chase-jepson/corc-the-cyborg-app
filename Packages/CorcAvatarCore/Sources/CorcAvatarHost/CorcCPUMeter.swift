#if DEBUG
import Darwin
import Foundation

/// CPU time of one process, for the still-pose guard and U1's per-state numbers. Debug builds only: it pairs with
/// `CorcWebHost.debugWebContentProcessIdentifier`, which reads a private WebKit property.
public enum CorcCPUMeter {
  /// User plus system CPU seconds the process has used so far, or nil when it cannot be read.
  public static func cpuSeconds(pid: Int32) -> Double? {
    var info = proc_taskinfo()
    let size = Int32(MemoryLayout<proc_taskinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
    var timebase = mach_timebase_info_data_t()
    guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { return nil }
    // The counters are in mach absolute time units.
    let nanoseconds = (info.pti_total_user + info.pti_total_system) * UInt64(timebase.numer) / UInt64(timebase.denom)
    return Double(nanoseconds) / 1_000_000_000
  }

  /// Average share of ONE core the process used over `seconds` of wall time (100 = one full core), or nil.
  public static func percentOfOneCore(pid: Int32, over seconds: TimeInterval) async -> Double? {
    guard let before = cpuSeconds(pid: pid) else { return nil }
    let started = Date()
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    guard let after = cpuSeconds(pid: pid) else { return nil }
    let wall = Date().timeIntervalSince(started)
    return wall > 0 ? 100 * (after - before) / wall : nil
  }
}
#endif
