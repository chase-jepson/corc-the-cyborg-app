import Darwin
import Foundation

/// Which files a process tree has open, read straight from the kernel (`libproc`) — how Corc
/// learns which Codex rollout file a pane's own process is writing. Read-only: never signals anything.
public enum ProcessOpenFiles {
  /// `root` followed by every descendant by parent-pid chain; empty when `root` no longer exists.
  public static func processTree(root: pid_t) -> [pid_t] {
    guard parentPID(of: root) != nil else { return [] }
    var childrenOf: [pid_t: [pid_t]] = [:]
    for pid in allPIDs() {
      guard let parent = parentPID(of: pid) else { continue }
      childrenOf[parent, default: []].append(pid)
    }
    var tree = [root]
    var queue = [root]
    while let current = queue.popLast() {
      for child in childrenOf[current] ?? [] where !tree.contains(child) {
        tree.append(child)
        queue.append(child)
      }
    }
    return tree
  }

  /// One open file of a process.
  public struct OpenFile: Sendable, Equatable {
    public let path: String
    /// Opened with write access (`FWRITE`) — Codex appends to the rollout of the conversation it runs;
    /// a read-only open (e.g. its /resume picker) is not that.
    public let isOpenForWrite: Bool
  }

  /// The files `pid` has open (vnode descriptors only). Empty when the process is gone or cannot be
  /// inspected.
  public static func openFiles(pid: pid_t) -> [OpenFile] {
    let neededBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard neededBytes > 0 else { return [] }
    let stride = MemoryLayout<proc_fdinfo>.stride
    // Room for descriptors opened between the size query and the read.
    var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(neededBytes) / stride + 16)
    let writtenBytes = descriptors.withUnsafeMutableBytes { raw in
      proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
    }
    guard writtenBytes > 0 else { return [] }
    return descriptors.prefix(Int(writtenBytes) / stride)
      .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) }
      .compactMap { openFile(pid: pid, descriptor: $0.proc_fd) }
  }

  /// The folder `pid` runs in (the kernel's real path); nil when the process is gone or can't be inspected,
  /// and when the folder at that path now is not the one it runs in — the kernel keeps the path of a folder
  /// removed since, and a path past `MAXPATHLEN` comes cut to its tail (review-cx7 LOW-1).
  public static func workingFolder(pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    let kernel = info.pvi_cdir.vip_vi.vi_stat
    var found = stat()
    guard !path.isEmpty, stat(path, &found) == 0, UInt32(bitPattern: found.st_dev) == kernel.vst_dev,
      found.st_ino == kernel.vst_ino
    else { return nil }
    return path
  }

  /// Every pid on the system (other users' processes simply show no open files).
  public static func allProcesses() -> [pid_t] {
    allPIDs()
  }

  /// `FWRITE` from <sys/fcntl.h> (kernel open-file flag; not exported to Swift).
  private static let openedForWriteFlag: UInt32 = 0x0002

  private static func openFile(pid: pid_t, descriptor: Int32) -> OpenFile? {
    var info = vnode_fdinfowithpath()
    let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    guard !path.isEmpty else { return nil }
    return OpenFile(path: path, isOpenForWrite: info.pfi.fi_openflags & openedForWriteFlag != 0)
  }

  private static func allPIDs() -> [pid_t] {
    let neededBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
    guard neededBytes > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(neededBytes) / MemoryLayout<pid_t>.size + 16)
    let writtenBytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(UInt32(PROC_ALL_PIDS), 0, raw.baseAddress, Int32(raw.count))
    }
    guard writtenBytes > 0 else { return [] }
    return pids.prefix(Int(writtenBytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
  }

  /// When `pid` started, from the kernel; nil when it is gone or cannot be inspected.
  public static func startTime(pid: pid_t) -> (seconds: UInt64, microseconds: UInt64)? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return (info.pbi_start_tvsec, info.pbi_start_tvusec)
  }

  private static func parentPID(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(bitPattern: info.pbi_ppid)
  }
}
