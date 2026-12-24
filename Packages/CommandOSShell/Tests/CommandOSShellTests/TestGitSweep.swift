import Darwin
import Foundation
@testable import CommandOSShell

/// lane-mark16 item 7 (review-mark6 R9 F7): a test's tear-down ends every `git` whose standard input is a file under the test's own folder (a fifo it feeds), by pid, also one
/// no file recorded. Every full run leaked about two `git hash-object --stdin` (stdin a /private/tmp/tegg-* fifo, ppid 1): a TERM trap that ran twice started a second `git`
/// over the recorded one, and a fifo holder opened without close-on-exec, inherited by that `git`, kept its input open for good.
enum TestGitSweep {
  /// Sends SIGKILL to each of this user's `git` processes (by executable name, `git` or a `git-*`) whose fd 0 is a path under `folder`; returns their pids.
  @discardableResult
  static func endGits(readingUnder folder: String) -> [pid_t] {
    guard let pids = ProcessTable.processes(ofUser: getuid()) else { return [] }
    let prefix = realPath(folder) + "/"
    var ended: [pid_t] = []
    for pid in pids where pid > 1 && pid != getpid() {
      guard let name = ProcessTable.executableName(of: pid), TrackedProcessTree.isGit(name: name) else { continue }
      guard let path = standardInputPath(of: pid), path.hasPrefix(prefix) else { continue }
      kill(pid, SIGKILL)
      ended.append(pid)
    }
    return ended
  }

  /// The path of the file `pid` has open as its standard input (`PROC_PIDFDVNODEPATHINFO`; a fifo reads as its path); nil for a pipe, a socket, or a process that can't be read.
  static func standardInputPath(of pid: pid_t) -> String? {
    var info = vnode_fdinfowithpath()
    let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    guard proc_pidfdinfo(pid, 0, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
    return withUnsafeBytes(of: info.pvip.vip_path) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  /// `path` with its links resolved (`/tmp` and `/var` are links to `/private/...`, which the kernel reports); `path` itself when it can't be resolved.
  private static func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
