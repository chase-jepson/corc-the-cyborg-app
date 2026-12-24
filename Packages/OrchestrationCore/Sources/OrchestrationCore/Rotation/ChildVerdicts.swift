import struct AgentSignalsCore.AgentTurnWindows
import CommandOSShell
import Foundation

/// Where the records placed each direct child of a pane's CLI, fixed once no record still to come can place it otherwise (lane-mark8 item 3, review-mark round 2 R1). The windows
/// keep the last 50 turns: without this, a dev server the agent started in turn 3 could no longer be placed at turn 54, and a hook born at turn 3's end would read as the agent's work.
///
/// A verdict is made at the first look that sees the child `settleAfter` past its birth. Not before: a hook run's line can be written a second or more after its helper was born on a
/// loaded Mac (lane-mark8 item 1), and the `Stop` that makes a process born with it a hook may not be read yet. Until then each look places it again. The tick looks every second, so
/// the windows of its birth are still kept: a turn takes a model call, and 50 of them don't fit in half a minute. Each verdict lasts as long as its process, by pid and start time; a
/// new CLI process in the pane starts over.
///
/// The startup decision is settled with the placement (lane-mark14 item 1, review-mark5 R5-E/F/H): whether the child is a startup child (`ProtectedOperationScan.isStartupChild`)
/// reads the same windows, which keep only the newest 100 calls of a turn, 50 turns and 256 stamps. Read again at each look, a Continue-turn job's call or the kickoff `Stop`
/// rolled off, and the job, or the kickoff Stop hook's orphan, turned into a startup child: unseen, and ended unnamed at retire. So the verdict holds either "a startup child" or
/// its placement, and a settled child is never read for its startup again. What else a child is by itself — Corc's helper, a launch-time member, the code-mode host, the sleep
/// inhibitor — is read at each look (`ProtectedOperationScan.directChild`).
///
/// A child that left the tree keeps its verdict while a recorded orphan names it as its origin (lane-mark12 item 3, review-mark3 R5-3): an orphan keeps the class of the tree it
/// came from, from the time it came. Re-placed by the windows 50 turns on, a hook's orphan read as the agent's work and retire ended it unnamed; a sub-agent's job whose stretch
/// rolled off read as the CLI's own. One that ended before any look saw it gets its verdict all the same, at the first look `settleAfter` past its birth.
public struct ChildVerdicts: Sendable, Equatable {
  /// One process for good: a pid another process reuses comes with a new start time.
  struct Key: Hashable, Sendable {
    let pid: Int32
    let startMicroseconds: UInt64

    init(_ entry: ProcessSnapshotEntry) {
      pid = entry.pid
      startMicroseconds = entry.startMicroseconds
    }

    init(_ identity: ProcessStartIdentity) {
      pid = identity.pid
      startMicroseconds = identity.startMicroseconds
    }
  }

  /// How long after its birth a child's verdict is fixed: every record that can place it has been written and read by then, and the startup window (15 s) is over.
  public static let settleAfter: TimeInterval = 30

  /// One child's settled verdict.
  enum Verdict: Sendable, Equatable {
    /// A child the CLI started as it started (`ProtectedOperationScan.isStartupChild`): unseen for good.
    case startupChild
    /// Any other: where the records placed it.
    case placed(AgentTurnWindows.Placement)
  }

  /// The CLI process these belong to.
  private var root: Key?
  private var settled: [Key: Verdict] = [:]

  public init() {}

  /// How many children have a verdict.
  public var count: Int { settled.count }

  /// The settled verdict of `entry`, a direct child of `root`; nil while it has none.
  func verdict(of entry: ProcessSnapshotEntry, under root: ProcessSnapshotEntry) -> Verdict? {
    guard self.root == Key(root) else { return nil }
    return settled[Key(entry)]
  }

  /// Notes one look at the CLI's tree, read with `turns` at `now`: each direct child of `root` born `settleAfter` or more before `now` with no verdict yet gets one: a startup
  /// child by `startupGrace` (`ProtectedOperationScan.isStartupChild`), or placed by these turns. `orphanOrigins`: the direct children the CLI's recorded orphans came under
  /// (`TrackedProcessTree.Orphan.origin`), gone or not, settled the same way. A child gone from the tree loses its verdict, unless an orphan still names it. `hookReach` and
  /// `startupGrace`: as the scan's (`ProtectedOperationScan`).
  public func noting(
    _ snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, at now: Date, hookReach: AgentTurnWindows.HookReach? = nil,
    orphanOrigins: [ProcessStartIdentity] = [], startupGrace: TimeInterval = ProtectedOperationScan.startupGrace
  ) -> ChildVerdicts {
    guard let rootEntry = snapshot.first(where: { $0.pid == root }) else { return self }
    var next = self.root == Key(rootEntry) ? self : ChildVerdicts()
    next.root = Key(rootEntry)
    let children = snapshot.filter { $0.pid != root && $0.parent == root }
    let births = children.map { (Key($0), $0.startMicroseconds) } + orphanOrigins.map { (Key($0), $0.startMicroseconds) }
    let kept = Set(births.map(\.0))
    next.settled = next.settled.filter { kept.contains($0.key) }
    let reach = hookReach ?? AgentTurnWindows.hookReach(for: turns.provider)
    for (key, start) in births where next.settled[key] == nil {
      let child = ProcessSnapshotEntry(pid: key.pid, parent: root, startMicroseconds: start, name: "")
      let birth = ProtectedOperationScan.birth(of: child)
      guard now.timeIntervalSince(birth) >= Self.settleAfter else { continue }
      let isStartup = ProtectedOperationScan.isStartupChild(child, of: rootEntry, grace: startupGrace, turns: turns, reach: reach)
      next.settled[key] = isStartup ? .startupChild : .placed(turns.place(birth, reach: reach))
    }
    return next
  }
}

/// Each pane's verdicts, noted by the tick and by a rotation's looks, which run on other threads.
public final class PaneChildVerdicts: @unchecked Sendable {
  private let lock = NSLock()
  private var verdicts: [UUID: ChildVerdicts] = [:]

  public init() {}

  public func value(of pane: UUID) -> ChildVerdicts {
    lock.withLock { verdicts[pane] ?? ChildVerdicts() }
  }

  /// `ChildVerdicts.noting`, applied to the pane's verdicts as they are now; returns the verdicts after it.
  @discardableResult
  public func note(
    _ snapshot: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, at now: Date, pane: UUID, hookReach: AgentTurnWindows.HookReach? = nil,
    orphanOrigins: [ProcessStartIdentity] = [], startupGrace: TimeInterval = ProtectedOperationScan.startupGrace
  ) -> ChildVerdicts {
    lock.withLock {
      let next = (verdicts[pane] ?? ChildVerdicts()).noting(
        snapshot, root: root, turns: turns, at: now, hookReach: hookReach, orphanOrigins: orphanOrigins, startupGrace: startupGrace)
      verdicts[pane] = next
      return next
    }
  }

  /// Drops the verdicts of panes that are gone.
  public func keep(only panes: Set<UUID>) {
    lock.withLock { verdicts = verdicts.filter { panes.contains($0.key) } }
  }
}
