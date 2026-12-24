import CommandOSShell
import Darwin
import Foundation
import WorktreeCore

/// Ends an audit CLI a crashed or force-quit Corc left running (plan A5) — only processes it can
/// PROVE are that run's:
///
/// - Leader alive with the recorded start time → SIGKILL to its group and to it. Its group is its
///   own: no other session can join it.
/// - Leader alive with another start time → its pid was reused: nothing is signalled.
/// - Leader dead → a process left in the recorded group is the run's only when it started at or
///   after the leader AND its working folder is inside the run's copy. Each proven one gets its own
///   SIGKILL; the group is never signalled as a whole. A group id can pass to a stranger's job once
///   the original group is gone (`git log | less` on the reused pid), so an unproven member is left
///   alone and the reason is recorded.
///
/// Claude's children stay in the CLI's group and in its working folder (PB0 A5). A process that left
/// the group (Codex's MCP child does) is `RunTreeSweep`'s, which runs first (PP3, O5).
enum RunProcessReaper {
  enum Verdict: Equatable {
    /// Nothing of the run was left.
    case gone
    /// Killed; `leftAlone` processes in the old group could not be proven the run's.
    case killed(leftAlone: Int)
    /// Nothing was signalled, and why.
    case leftAlone(String)
  }

  static let pollInterval: Duration = .milliseconds(20)
  /// `pbi_status` of a process that has exited and waits to be reaped.
  static let zombieStatus = UInt32(SZOMB)

  /// Signals as the rules above say, then waits up to `wait` for every signalled process to exit.
  /// `copyRoot`: the run's copy (canonical); nil when the run made none, so nothing in a dead
  /// leader's group can be proven.
  static func kill(_ recorded: ProcessStartIdentity, copyRoot: String?, wait: Duration) async -> Verdict {
    let group = recorded.processGroupID
    if let leader = ProcessStartIdentity.read(pid: recorded.pid) {
      guard leader.isSameProcess(as: recorded) else {
        return .leftAlone("Process \(recorded.pid) is now another program, so it was left alone.")
      }
      if group == recorded.pid { killpg(group, SIGKILL) }
      Darwin.kill(recorded.pid, SIGKILL)
      await waitUntilGone([recorded.pid] + members(ofGroup: group, startedSince: recorded), wait: wait)
      return .killed(leftAlone: 0)
    }
    let left = members(ofGroup: group, startedSince: recorded)
    guard !left.isEmpty else { return .gone }
    let proven = left.filter { pid in
      guard let copyRoot, let folder = workingFolder(of: pid) else { return false }
      return PathIdentity.contains(copyRoot, folder)
    }
    guard !proven.isEmpty else {
      return .leftAlone(
        "\(left.count) process(es) in the run's old group \(group) were left alone: none could be proven the audit's.")
    }
    for pid in proven { Darwin.kill(pid, SIGKILL) }
    await waitUntilGone(proven, wait: wait)
    return .killed(leftAlone: left.count - proven.count)
  }

  /// Live (not zombie) processes in `group` that started no earlier than the recorded leader.
  static func members(ofGroup group: Int32, startedSince recorded: ProcessStartIdentity) -> [Int32] {
    guard group > 1 else { return [] }
    var pids = [Int32](repeating: 0, count: 1_024)
    let bytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(bitPattern: group), raw.baseAddress, Int32(raw.count))
    }
    guard bytes > 0 else { return [] }
    let count = min(Int(bytes) / MemoryLayout<Int32>.size, pids.count)
    return pids.prefix(count).filter { pid in
      guard pid > 0, let info = info(of: pid), info.pbi_status != zombieStatus else { return false }
      let started = UInt64(info.pbi_start_tvsec) &* 1_000_000 &+ UInt64(info.pbi_start_tvusec)
      return started >= recorded.startMicroseconds && Int32(bitPattern: info.pbi_pgid) == group
    }
  }

  /// The process's current working folder (the kernel's real path); nil when it can't be read.
  static func workingFolder(of pid: Int32) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    return path.isEmpty ? nil : path
  }

  static func waitUntilGone(_ pids: [Int32], wait: Duration) async {
    let clock = ContinuousClock()
    let deadline = clock.now + wait
    while clock.now < deadline, pids.contains(where: isRunning) {
      try? await Task.sleep(for: pollInterval)
    }
  }

  /// `pid` names a process that has not exited (present and not a zombie).
  static func isRunning(_ pid: Int32) -> Bool {
    guard let info = info(of: pid) else { return false }
    return info.pbi_status != zombieStatus
  }

  static func info(of pid: Int32) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return nil }
    return info
  }

  /// L3: a swept audit's `/tmp/cc-socks/<pid>.sock` (a SIGKILLed `claude -p` leaves it; PB0 V7). It is
  /// removed only when nothing can own it: no process runs under that pid now (or the recorded one
  /// is a zombie), the file is a socket of this user, and it was made no earlier than the recorded
  /// process started. `ClaudeSocketCleanup`'s rules, for a child Corc can no longer reap.
  @discardableResult
  static func removeStaleSocket(of recorded: ProcessStartIdentity, directory: String) -> Bool {
    if let present = ProcessStartIdentity.read(pid: recorded.pid) {
      guard present.isSameProcess(as: recorded), info(of: recorded.pid)?.pbi_status == zombieStatus else { return false }
    }
    let path = "\(directory)/\(recorded.pid).sock"
    var status = stat()
    guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFSOCK, status.st_uid == getuid() else { return false }
    let born = UInt64(status.st_birthtimespec.tv_sec) &* 1_000_000 &+ UInt64(status.st_birthtimespec.tv_nsec / 1_000)
    guard born >= recorded.startMicroseconds else { return false }
    return unlink(path) == 0
  }
}
