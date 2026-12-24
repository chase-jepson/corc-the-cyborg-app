import Darwin
import Foundation

/// Finds processes working inside a folder (§3b S4): an agent, a dev server, or a shell someone left
/// `cd`'d into a copy. Removing the copy would pull the folder out from under them.
public protocol WorktreeProcessScanning: Sendable {
  /// Process ids whose current directory is `path` or anywhere beneath it. Throws when the process
  /// list can't be read, so the caller never mistakes "couldn't look" for "nothing running".
  func processes(workingInside path: String) throws -> [Int32]
}

public struct WorktreeProcessScanFailed: Error, Equatable, Sendable {}

/// Every process on the Mac, not just Corc's own: `proc_listallpids` + `PROC_PIDVNODEPATHINFO`
/// (the current directory). Other users' processes can't be read without privileges and are
/// skipped; this user's are all visible. This process itself is never counted.
///
/// Limits (L4): the scan is a snapshot — a process can `cd` into the copy right after it (the
/// remover re-scans under the copy's lock, which narrows but doesn't close that window). Only the
/// current directory is checked: a process with files open inside the copy but working elsewhere
/// isn't seen, and neither is another user's process.
public struct LiveWorktreeProcessScanner: WorktreeProcessScanning {
  /// Headroom for processes started between sizing the buffer and filling it.
  private static let extraSlots = 64

  public init() {}

  public func processes(workingInside path: String) throws -> [Int32] {
    let folder = PathIdentity.canonical(path)
    let foldedFolder = folder.lowercased()
    return try Self.allProcessIDs().filter { pid in
      guard pid > 0, pid != getpid(), let cwd = Self.currentDirectory(of: pid) else { return false }
      // Cheap prefix test first (case-folded, so it never misses); the real check follows it.
      guard cwd.lowercased().hasPrefix(foldedFolder) else { return false }
      return PathIdentity.contains(folder, cwd)
    }.sorted()
  }

  private static func allProcessIDs() throws -> [pid_t] {
    let estimate = proc_listallpids(nil, 0)
    guard estimate > 0 else { throw WorktreeProcessScanFailed() }
    var pids = [pid_t](repeating: 0, count: Int(estimate) + extraSlots)
    let count = pids.withUnsafeMutableBytes { buffer in
      proc_listallpids(buffer.baseAddress, Int32(buffer.count))
    }
    guard count > 0 else { throw WorktreeProcessScanFailed() }
    return Array(pids.prefix(Int(count)))
  }

  private static func currentDirectory(of pid: pid_t) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
      String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return path.isEmpty ? nil : path
  }
}
