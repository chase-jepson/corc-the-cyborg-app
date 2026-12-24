import Darwin
import Foundation

// ProcessTreeShutdown — the app-quit teardown: every live session's owned tree under ONE shared deadline.
//
// `stop()` tears one tree down at 250 ms per stage, which suits closing one pane, but quitting with N
// sessions that way takes N times as long. Quit runs each stage across ALL trees at once instead:
// SIGHUP to everything, one shared grace for all of it to exit, then SIGKILL sweeps until the trees
// are empty or the kill budget runs out — so a quit can never hang. (No SIGTERM stage: a Codex session
// ignores it, and it would cut short an agent that is still exiting cleanly on SIGHUP.)
//
// Every stage re-reads each tree (a late fork is caught) and KEEPS the survivors it already knew: a
// child whose parent dies is re-parented to launchd and leaves the ppid walk, so a setsid child of a
// dead leader is only reachable through the earlier read. Each signal re-checks the pid's identity
// first, so a recycled pid is never signaled. Identity here is pid + start time: a process that
// `exec`s after it was read (the fork-to-exec race), or whose binary an update replaced, is still the
// same process and still ours — a recycled pid never carries the old start time.
//
// It never touches a PTY master. On macOS `close`/`dup2` of a master BLOCKS while the pane's read
// loop sits in `read()` — measured: until the child exits — so the read loop closes the master itself
// once the tree is gone.

extension ProcessTreeController {
  /// How long every tree, together, gets to exit on SIGHUP before SIGKILL.
  public static let shutdownGraceMilliseconds = 1_000
  /// After the grace: how long SIGKILL keeps sweeping (late forks) and waiting for the dead to go.
  public static let shutdownKillBudgetMilliseconds = 500

  /// Tear down every tree in `trees` at once. Returns one report per tree, in order.
  public static func shutDown(
    _ trees: [ProcessTreeController],
    graceMilliseconds: Int = shutdownGraceMilliseconds,
    killBudgetMilliseconds: Int = shutdownKillBudgetMilliseconds
  ) -> [TeardownReport] {
    var run = ShutdownRun(trees: trees)
    let start = nowMilliseconds()
    run.collect()
    run.signal(.sighup)
    run.awaitExits(until: start + graceMilliseconds, stage: .sighup)
    let killDeadline = start + graceMilliseconds + killBudgetMilliseconds
    repeat {
      run.collect()
      run.signal(.sigkill)
      run.awaitExits(until: min(nowMilliseconds() + killSweepMilliseconds, killDeadline), stage: .sigkill)
    } while !run.isFinished && nowMilliseconds() < killDeadline
    return run.reports()
  }

  /// How long one SIGKILL sweep waits before re-reading the trees for late forks.
  static let killSweepMilliseconds = 50
}

/// The mutable state of one `shutDown` call: which owned pids are still alive, and what happened to
/// each tree's processes so far.
private struct ShutdownRun {
  private let trees: [ProcessTreeController]
  /// Alive owned processes, keyed by pid → (tree index, process). A pid belongs to the first tree
  /// that found it.
  private var alive: [pid_t: (tree: Int, process: OwnedProcess)] = [:]
  private var terminated: [[TerminatedProcess]]
  private var refusals: [[SignalRefusal]]
  /// Pids refused once are never signaled again, even if a later read finds them.
  private var refused: Set<pid_t> = []

  init(trees: [ProcessTreeController]) {
    self.trees = trees
    terminated = Array(repeating: [], count: trees.count)
    refusals = Array(repeating: [], count: trees.count)
  }

  var isFinished: Bool { alive.isEmpty }

  /// Add every live owned pid each tree has now to the alive set (survivors already there stay). A
  /// tree is read only while its leader pid is still ours: once the leader is gone its pid, process
  /// group, and ppid walk may belong to strangers — an exited pane's leader can be long gone by quit.
  mutating func collect() {
    for (index, tree) in trees.enumerated() where tree.leaderIsStillOurs() {
      let (owned, treeRefusals) = tree.authorizedOwnedProcesses(acceptingSameProcess: true)
      for refusal in treeRefusals where !refused.contains(refusal.pid) {
        refused.insert(refusal.pid)
        refusals[index].append(refusal)
      }
      for process in owned where alive[process.pid] == nil && !refused.contains(process.pid) {
        alive[process.pid] = (tree: index, process: process)
      }
    }
  }

  /// Send `stage`'s signal to every alive pid that is still the same process (pid + start time — so
  /// one that `exec`d since it was read is still signaled). A different start time is a recycled pid:
  /// refused and dropped, never signaled.
  mutating func signal(_ stage: TeardownStage) {
    for (pid, entry) in alive {
      guard let live = ProcessIdentity.capture(pid: pid) else { continue }  // gone; awaitExits records it
      guard entry.process.identity.isSameProcess(as: live) else {
        alive.removeValue(forKey: pid)
        refused.insert(pid)
        refusals[entry.tree].append(SignalRefusal(
          pid: pid, reason: "identity mismatch (pid reuse) for role \(entry.process.role)"))
        continue
      }
      kill(pid, stage.signalNumber)
    }
  }

  /// Poll until every alive pid is gone or `until` passes, crediting each exit to `stage`.
  mutating func awaitExits(until: Int, stage: TeardownStage) {
    while true {
      for (pid, entry) in alive where !ProcessTreeController.processIsAlive(pid) {
        alive.removeValue(forKey: pid)
        terminated[entry.tree].append(TerminatedProcess(
          role: entry.process.role, identity: entry.process.identity, terminatingStage: stage))
      }
      if alive.isEmpty || ProcessTreeController.nowMilliseconds() >= until { return }
      ProcessTreeController.sleepMilliseconds(ProcessTreeController.pollIntervalMilliseconds)
    }
  }

  func reports() -> [TeardownReport] {
    trees.enumerated().map { index, tree in
      TeardownReport(
        sessionID: tree.sessionID,
        terminated: terminated[index],
        survivors: alive.filter { $0.value.tree == index }.map(\.key).sorted(),
        refusals: refusals[index])
    }
  }
}
