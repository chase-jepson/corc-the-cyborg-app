import struct AgentSignalsCore.AgentTurnWindows
import CommandOSShell
import Foundation

/// What retire leaves alone of the CLI's recorded tree (lane-mark12 items 1 and 2): the orphans of the CLI's own trees (`ProtectedOperationScan.sparedOrphans`). The App's retire
/// and the fake CLI's harness both ask it, then end the rest by `AgentPaneProcesses.end(_:sparing:)`.
///
/// Retire looks at the pane before it signals: its tree, a drain of its signals and the verdict note. That look is new since main, and a stuck read hung retire after the switch:
/// the old CLI stayed alive, the run sat in `retiring` with the arbiter's lease, and Continue never went (review-mark3 R5-1). So the look is bounded by the run's own process
/// read deadline. A look that doesn't answer in time, or can't read (nil), spares EVERY recorded orphan: nothing is stopped unread, and a leak is the safe side. With no orphan
/// on record there is no look at all, so Claude's plain retire takes no new wait.
public enum RetireSparing {
  /// One look at the pane's CLI for retire: its root as read now, its turns, its launch-time set and its children's verdicts.
  public struct Look: Sendable {
    public let root: ProcessSnapshotEntry
    public let turns: AgentTurnWindows
    public let launchTime: LaunchTimeProcesses
    public let verdicts: ChildVerdicts

    public init(root: ProcessSnapshotEntry, turns: AgentTurnWindows, launchTime: LaunchTimeProcesses, verdicts: ChildVerdicts) {
      self.root = root
      self.turns = turns
      self.launchTime = launchTime
      self.verdicts = verdicts
    }
  }

  /// How long retire's look may take: the run's own process read deadline (`RotationCoordinator.processReadDeadline`, 5 s).
  public static let lookDeadline: TimeInterval = 5

  /// The processes of `orphans` retire leaves alone. No orphans: none, and no look. A look that answers within `deadline`: those of the CLI's own trees, or with no origin on
  /// record. One that can't read or doesn't answer in time: all of them. `startupGrace` and `hookReach`: as the scans' (a test's fake CLI gives its own).
  ///
  /// `orphans` reads the pane's orphans now: once before the look, to know whether to take one, and again after it (lane-mark13 item 7, review-mark4 F7). The look takes up to
  /// its deadline, and an orphan made during it was never read, so it got SIGTERM. Now the second read is the one the look classes; with a look that failed, every orphan either
  /// read found is spared.
  public static func spared(
    _ orphans: () -> [TrackedProcessTree.Orphan], deadline: TimeInterval = lookDeadline, startupGrace: TimeInterval = ProtectedOperationScan.startupGrace,
    hookReach: AgentTurnWindows.HookReach? = nil, look: @escaping @Sendable () async -> Look?
  ) async -> [ProcessStartIdentity] {
    let before = orphans()
    guard !before.isEmpty else { return [] }
    let answered = await BoundedWork.within(deadline, look)
    let after = orphans()
    guard let answered, let found = answered else {
      return (before + after).map(\.process).reduce(into: []) { kept, process in if !kept.contains(process) { kept.append(process) } }
    }
    return ProtectedOperationScan.sparedOrphans(
      after, root: found.root, turns: found.turns, startupGrace: startupGrace, launchTime: found.launchTime, hookReach: hookReach, verdicts: found.verdicts)
  }
}
