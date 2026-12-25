import Darwin
import Foundation

/// Stops a git process together with everything it started. Signalling git alone is not enough: a
/// hook it runs (e.g. a hung post-checkout hook) survives git's exit, re-parented to launchd, and
/// keeps git's output pipes open. So the descendants are collected WHILE git still exists (after it
/// exits their parent pid is 1 and the chain is lost), then every one gets SIGTERM — deepest first,
/// git last — so git can still clean up its own lock files.
enum GitProcessTree {
  static func terminate(root: pid_t) {
    signal(root, SIGTERM)
  }

  /// SIGKILL for a tree that ignored SIGTERM.
  static func kill(root: pid_t) {
    signal(root, SIGKILL)
  }

  private static func signal(_ root: pid_t, _ signal: Int32) {
    for pid in descendants(of: root).reversed() {
      Darwin.kill(pid, signal)
    }
    Darwin.kill(root, signal)
  }

  /// Every descendant of `root`, parents before children.
  static func descendants(of root: pid_t) -> [pid_t] {
    var childrenOf: [pid_t: [pid_t]] = [:]
    for pid in allPIDs() {
      guard let parent = parentPID(of: pid) else { continue }
      childrenOf[parent, default: []].append(pid)
    }
    var result: [pid_t] = []
    var queue = [root]
    while !queue.isEmpty {
      let current = queue.removeFirst()
      for child in childrenOf[current] ?? [] where child != root && !result.contains(child) {
        result.append(child)
        queue.append(child)
      }
    }
    return result
  }

  private static func allPIDs() -> [pid_t] {
    let neededBytes = proc_listallpids(nil, 0)
    guard neededBytes > 0 else { return [] }
    // Room for processes started between the size query and the read.
    var pids = [pid_t](repeating: 0, count: Int(neededBytes) + 64)
    let count = pids.withUnsafeMutableBytes { raw in
      proc_listallpids(raw.baseAddress, Int32(raw.count))
    }
    guard count > 0 else { return [] }
    return Array(pids.prefix(Int(count))).filter { $0 > 0 }
  }

  private static func parentPID(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
  }
}

/// Shared between a cancellable git run and its task's cancellation handler. Whichever comes second
/// — the process starting or the cancellation — does the terminating, so a cancel that lands before
/// git has started still stops it.
final class GitRunCancellation: @unchecked Sendable {
  /// How long git gets after SIGTERM before SIGKILL.
  static let defaultKillGrace: TimeInterval = 3

  private let lock = NSLock()
  private let killGrace: TimeInterval
  private var pid: pid_t?
  private var isReaped = false
  private var isCancelledValue = false

  init(killGrace: TimeInterval = defaultKillGrace) {
    self.killGrace = killGrace
  }

  var isCancelled: Bool { lock.withLock { isCancelledValue } }

  /// Before each process of the run: the lookups come first, then the command. The one before it has been reaped.
  func starting() {
    lock.withLock {
      isReaped = false
      pid = nil
    }
  }

  /// Records the started process, and stops it when the cancel came while it was starting.
  /// A pid that arrives after the reap (git exited at once) is not kept, and not signalled.
  func started(_ processID: pid_t) {
    let mustStop = lock.withLock { () -> Bool in
      guard !isReaped else { return false }
      pid = processID
      return isCancelledValue
    }
    if mustStop { stop(processID) }
  }

  /// Git has been reaped: its pid may be reused by an unrelated process from now on, so a late
  /// cancel must not signal it. Called from the termination handler, right at the reap.
  func exited() {
    lock.withLock {
      isReaped = true
      pid = nil
    }
  }

  /// SIGTERM now; SIGKILL after `killGrace` if git still hasn't been reaped (it ignored SIGTERM).
  func cancel() {
    let running = lock.withLock { () -> pid_t? in
      isCancelledValue = true
      return pid
    }
    if let running { stop(running) }
  }

  private func stop(_ running: pid_t) {
    GitProcessTree.terminate(root: running)
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killGrace) { [self] in
      let stillRunning = lock.withLock { pid == running }
      if stillRunning { GitProcessTree.kill(root: running) }
    }
  }
}
