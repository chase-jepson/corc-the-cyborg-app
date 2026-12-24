import Darwin
import Foundation
import TerminalCore

@testable import SessionPaneCore

/// Test hygiene: the identity (pid + start time) of every fixture process a test launched, captured at
/// spawn — the session leader and any child it already has. `killSurvivors()` SIGKILLs each one that is
/// still the same process, and the leader's whole process group with it. Call it from `tearDown`, which
/// runs even when the test failed: a stuck teardown once left `trap '' TERM HUP INT` loops running.
final class SpawnedFixtures {
  private var identities: [ProcessIdentity] = []

  /// Record pane `id`'s leader (and its current children) right after `create` / `relaunch`.
  @discardableResult
  func record(_ registry: SessionRegistry, _ id: UUID) -> UUID {
    guard let leader = registry.pane(id)?.session.childPID else { return id }
    identities += ([leader] + Self.children(of: leader)).compactMap(ProcessIdentity.capture(pid:))
    return id
  }

  func killSurvivors() {
    for recorded in identities {
      guard let live = ProcessIdentity.capture(pid: recorded.pid), recorded.isSameProcess(as: live) else { continue }
      if recorded.processGroupID == recorded.pid { killpg(recorded.pid, SIGKILL) }
      kill(recorded.pid, SIGKILL)
    }
    identities = []
  }

  private static func children(of parent: pid_t) -> [pid_t] {
    let allPidsSelector = UInt32(1)  // PROC_ALL_PIDS
    let neededBytes = proc_listpids(allPidsSelector, 0, nil, 0)
    guard neededBytes > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(neededBytes) / MemoryLayout<pid_t>.size + 16)
    let writtenBytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(allPidsSelector, 0, raw.baseAddress, Int32(raw.count))
    }
    guard writtenBytes > 0 else { return [] }
    return pids.prefix(Int(writtenBytes) / MemoryLayout<pid_t>.size).filter { pid in
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout<proc_bsdinfo>.size)
      return pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
        && pid_t(bitPattern: info.pbi_ppid) == parent
    }
  }
}
