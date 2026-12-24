import Darwin
import Foundation

/// A process tree this app watches but does not reap — an agent pane's CLI, which its PTY read loop
/// reaps — and ends by signal only (core-three A8, I19): SIGTERM to the root and every tracked
/// descendant, up to a grace for them to exit, then the late-fork SIGKILL sweep BoundedProcess uses
/// (`ProcessTreeTracker.killUntilNothingIsAlive`). It never writes to the process: retiring never types.
///
/// Every signal goes by pid, and only while that pid still has the start time recorded for it. The
/// root's process group is never signalled as a group; a recorded descendant that leads a group of its
/// own is, after the same check (`ProcessTreeTracker.signalDescendants`: Codex starts its MCP server as
/// a group leader).
///
/// Call `refresh()` while the tree runs: a descendant whose parent dies is reparented to launchd and
/// leaves the parent walk, so only an earlier look can still reach it. Honest limit, as for
/// BoundedProcess: a descendant that is born and loses its parent between two looks is never recorded.
///
/// Honest limit (review-i1c B3): such a descendant that stays in the ROOT's process group is never
/// signalled here, since the root's group is never signalled as a group. It keeps that group answering
/// (`isAnyAlive`), so `end()` returns false once the grace and the kill sweep's budget
/// (`killSweepBudget`, 0.5 s) have passed. The App's close and discard then run `pane.close()`, whose
/// teardown (TerminalCore's `ProcessTreeController.stop`) walks the leader's group only while the leader
/// is not yet reaped. Launch recovery keeps a generation whose end returned false awaiting retirement,
/// and tries to end it again at the next launch.
public final class TrackedProcessTree: @unchecked Sendable {
  /// How long the SIGKILL sweep goes on while something it signals is still alive.
  public static let killSweepBudget = BoundedProcess.killSweepBudget
  /// How often the grace after SIGTERM looks at the tree again, for children forked while it shuts down.
  static let graceRefreshInterval: TimeInterval = 0.1
  static let gracePollInterval: TimeInterval = 0.02

  /// The root, taken as the leader of its own process group: a PTY child is a session leader
  /// (`login_tty` calls `setsid`), whatever group an early read of it saw.
  public let root: ProcessStartIdentity
  private let lock = NSLock()
  private var tracker: ProcessTreeTracker

  public convenience init(root: ProcessStartIdentity) {
    self.init(root: root, recorded: [], children: { ProcessTable.children(of: $0) })
  }

  /// Tests hand in recorded descendants, a child listing and a group listing.
  init(
    root: ProcessStartIdentity, recorded: [ProcessStartIdentity], children: @escaping (Int32) -> [Int32],
    groupMembers: @escaping (Int32) -> [Int32]? = { ProcessTable.members(ofGroup: $0) }
  ) {
    let leader = ProcessStartIdentity(pid: root.pid, processGroupID: root.pid, startMicroseconds: root.startMicroseconds)
    self.root = leader
    tracker = ProcessTreeTracker(root: leader, recorded: recorded, children: children, groupMembers: groupMembers)
  }

  /// Records the tree's current descendants; the root is walked only while it is still itself.
  public func refresh() {
    lock.withLock { _ = tracker.refresh(walkingRoot: isRootPresent) }
  }

  /// The descendants on record now.
  public var descendants: [ProcessStartIdentity] {
    lock.withLock { Array(tracker.descendants.values) }
  }

  /// Whether anything the tree's signals reach has not exited yet.
  public var isAnyAlive: Bool {
    lock.withLock { tracker.isAnyAlive }
  }

  /// A recorded descendant that still runs but has left the root's tree (lane-mark10 item 6): its parent ended, and launchd took it. `origin`: the root's direct child it came
  /// under, as recorded; nil when none was. `originName`: that child's executable name, read when it was recorded (lane-mark12 item 13); nil when it couldn't be.
  public struct Orphan: Sendable, Equatable {
    public let process: ProcessStartIdentity
    public let origin: ProcessStartIdentity?
    public let originName: String?

    public init(process: ProcessStartIdentity, origin: ProcessStartIdentity?, originName: String? = nil) {
      self.process = process
      self.origin = origin
      self.originName = originName
    }
  }

  /// The tree's orphans now, by pid.
  public var orphans: [Orphan] {
    lock.withLock { tracker.orphans(walkingRoot: isRootPresent).map { Orphan(process: $0.process, origin: $0.origin, originName: $0.originName) } }
  }

  /// The root itself runs: same pid and start time, and not a zombie.
  public var isRootRunning: Bool {
    guard let live = ProcessStartIdentity.readWithExit(pid: root.pid) else { return false }
    return root.isSameProcess(as: live.identity) && !live.hasExited
  }

  /// SIGTERM (and SIGCONT, so a stopped process handles it) to the root and the recorded tree; up to
  /// `grace` for all of it to exit, looking at the tree again as it shuts down; then SIGKILL, pass after
  /// pass, until nothing is alive or `killBudget` has passed. Blocks the calling thread for up to
  /// `grace + killBudget`. True when nothing it can reach is left alive; false while the root's group
  /// still answers (the B3 limit above).
  ///
  /// `sparing`: recorded descendants left off first, by pid and start time (lane-mark10 item 6): no signal reaches them, and they count for nothing alive. Only ones that have left
  /// the root's tree belong here: one still under it is walked again from its parent.
  ///
  /// `neverGit`: Corc never stops `git` (lane-mark13 item 1), so the end looks for one by name right before each signal it sends (`GitSparing`). A tree it leaves running ends false.
  /// With `.eachChild`, the root's own signal waits up to `rootGitWait` while a `git` runs where the root's end would reach it (lane-mark14 item 3, `EndReport.isRootLeft`).
  public func end(
    grace: TimeInterval, killBudget: TimeInterval = killSweepBudget, sparing: [ProcessStartIdentity] = [], neverGit: GitSparing? = nil,
    rootGitWait: TimeInterval = rootGitWaitLimit
  ) -> Bool {
    endReport(grace: grace, killBudget: killBudget, sparing: sparing, neverGit: neverGit, rootGitWait: rootGitWait).isEnded
  }

  /// What one end did (lane-mark14 items 3 and 5): retire builds its stopped note from what it ended, and journals what it left running for a `git`.
  public struct EndReport: Sendable, Equatable {
    /// Nothing the tree's signals reach is left alive.
    public let isEnded: Bool
    /// The processes the end left running for a `git`, by pid: each target with a `git` in its tree (`GitSparing.eachChild`), and the root itself when `isRootLeft`.
    public let leftForGit: Set<Int32>
    /// The root got no signal: a `git` still ran where its end would reach it after `rootGitWait` (`GitSparing.eachChild`). Nor did any other target of the tree (lane-mark16
    /// item 2): the whole CLI is left running while that `git` runs. A leak, never a git kill, and never a git that waits on a stopped CLI.
    public let isRootLeft: Bool
    /// Each `git` the end found, by pid, with its executable's name.
    public let gits: [Int32: String]
    /// Everything the end signalled has ended: only what it left for a `git` (`leftForGit`) still runs. Retire's stopped note names what it stopped only then.
    public let isEndedButForGit: Bool
    /// lane-mark15 item 3: each recorded descendant this end sent SIGTERM while it still ran, by pid. One that ended by itself before the end got there is not here.
    public let signalled: Set<Int32>

    public init(
      isEnded: Bool, leftForGit: Set<Int32> = [], isRootLeft: Bool = false, gits: [Int32: String] = [:], isEndedButForGit: Bool? = nil, signalled: Set<Int32> = []
    ) {
      self.isEnded = isEnded
      self.isEndedButForGit = isEndedButForGit ?? isEnded
      self.leftForGit = leftForGit
      self.isRootLeft = isRootLeft
      self.gits = gits
      self.signalled = signalled
    }
  }

  /// An end holds the root for a `git` now (under `lock`; lane-mark15 item 1), until an end finds none in its reach: a later end does not wait for it again.
  private var isHoldingRoot = false
  /// What the end that runs now sent SIGTERM while it still ran (under `lock`; `EndReport.signalled`).
  private var terminated: Set<Int32> = []

  /// How long retire's end waits for a `git` the root's end would reach before it leaves the root running (lane-mark14 item 3): long enough for the CLI's own between-turn
  /// `git status` or a status line's `git`, bounded so a hung `git fetch` costs a leak, never a kill, and never an endless wait. It runs after the cutover: the owner sees the
  /// fresh session all through it.
  public static let rootGitWaitLimit: TimeInterval = 30
  /// How often that wait looks again.
  public static let rootGitPoll: TimeInterval = 0.5

  /// `end`, with what it did (`EndReport`).
  ///
  /// lane-mark15 item 1 (review-mark5 R8 F1): with `.eachChild`, the root waits up to `rootGitWait` for a `git` its end would reach, before any other target is signalled, so
  /// the CLI is not provoked into a turn while it waits. A `git` that still runs then: the root is held (`holdTheRoot`), and nothing of the tree is signalled. lane-mark16 item 2
  /// (review-mark6 R9 F2) removed lane-mark15's freeze (a SIGSTOP of the root): a stopped CLI blocked a `git` that waited on it through a localhost proxy or a pty, which no
  /// look at pipes can see, and live under a hook the freeze never happened at all. A held root stays held until an end finds no `git` in its reach: that end ends the tree as
  /// any end does, with no second wait (`AgentPaneProcesses.endKeepingGit` looks again quietly between them, every `rootGitPoll`).
  public func endReport(
    grace: TimeInterval, killBudget: TimeInterval = killSweepBudget, sparing: [ProcessStartIdentity] = [], neverGit: GitSparing? = nil,
    rootGitWait: TimeInterval = rootGitWaitLimit
  ) -> EndReport {
    lock.withLock {
      tracker.gitSparing = neverGit
      terminated = []
      defer { tracker.endGitRule() }
      tracker.refresh(walkingRoot: isRootPresent)
      // Before the spared ones go off the record (lane-mark14 item 2, review-mark5 R5-A): a spared orphan's `git` leaves the target it came from alone.
      guard tracker.noteGit() else { return report(isEnded: false, isRootLeft: true) }
      tracker.forget(sparing)
      if neverGit == .eachChild, !waitForTheRootsGit(within: isHoldingRoot ? 0 : rootGitWait) {
        return holdTheRoot()
      }
      // No `git` in the root's reach: a root held for one ends now, as any root does here.
      isHoldingRoot = false
      signalTree(SIGTERM)
      signalTree(SIGCONT)
      return endTheRest(grace: grace, killBudget: killBudget, neverGit: neverGit)
    }
  }

  /// The grace and the sweep, after the SIGTERMs (called under `lock`).
  private func endTheRest(grace: TimeInterval, killBudget: TimeInterval, neverGit: GitSparing?) -> EndReport {
    // A `git` the grace found (`.wholeTree`) stops its looks; the sweep's own first look, right after, sends nothing while that `git` runs (lane-mark14 item 8).
    waitForExit(within: grace)
    let gitInGroup = tracker.gitInGroup
    let group = root.processGroupID
    let isSwept = tracker.killUntilNothingIsAlive(
      budget: killBudget, interval: BoundedProcess.killSweepInterval, walkingRoot: { isRootPresent },
      signalRoot: {
        // A `git` born in the root's group during the grace: the root's SIGKILL goes only with none there.
        guard neverGit != .eachChild || gitInGroup(group) == nil else { return }
        signalRoot(SIGKILL)
      })
    return report(isEnded: isSwept && !tracker.isAnyAlive, isRootLeft: false)
  }

  /// lane-mark16 item 2 (review-mark6 R9 F2): a `git` still runs in the root's reach after the wait (called under `lock`). Nothing of the tree is signalled, the root and its
  /// other targets alike: no SIGSTOP and no SIGTERM, so a `git` that waits on the CLI (a pipe, a socket, a pty, a proxy the CLI hosts) is never kept waiting by a stopped or
  /// ended CLI. A leak while that `git` runs, never a kill. The CLI ends within about a second of that `git`'s end (`AgentPaneProcesses.endKeepingGit`).
  private func holdTheRoot() -> EndReport {
    isHoldingRoot = true
    return report(isEnded: false, isRootLeft: true)
  }

  /// What one quiet look at a held root found (`lookAtTheHeldRoot`).
  public enum HeldRootLook: Sendable, Equatable {
    /// A `git` still runs where the root's end would reach it: the root stays held.
    case gitRuns
    /// None does (or the root is gone): an end may finish the tree now.
    case noGit
    /// An end runs now: nothing was looked at.
    case busy
  }

  /// lane-mark15 item 1 (d): one look for a `git` in the held root's reach, between ends, with no signal to any process and no wait. Never blocks on an end that runs: that
  /// is `.busy`.
  public func lookAtTheHeldRoot() -> HeldRootLook {
    guard lock.try() else { return .busy }
    defer { lock.unlock() }
    tracker.refresh(walkingRoot: isRootPresent)
    defer { tracker.endGitRule() }
    guard isRootPresent, tracker.gitTheRootsEndReaches() != nil else { return .noGit }
    return .gitRuns
  }

  /// The report of the end that runs now (called under `lock`).
  private func report(isEnded: Bool, isRootLeft: Bool) -> EndReport {
    let left = tracker.leftForGit.union(isRootLeft ? [root.pid] : [])
    let isEndedButForGit = isEnded || !tracker.isAnyAlive(besides: left, countingRootsGroup: !isRootLeft)
    return EndReport(
      isEnded: isEnded, leftForGit: left, isRootLeft: isRootLeft, gits: tracker.gitsSeen, isEndedButForGit: isEndedButForGit, signalled: terminated)
  }

  /// lane-mark14 item 3 (review-mark5 R5-C): the root is a terminal's session leader, and when it exits the kernel hangs up the terminal's foreground group, which is the CLI's
  /// own. So a `git` the CLI runs in its own group (between turns, for its status line) dies with the root though no signal is sent to it, and one in its tree may die as the CLI
  /// shuts down. Looks again every `rootGitPoll` while one runs, up to `seconds`. True when none runs (the root may be signalled); false when one still ran at the end.
  private func waitForTheRootsGit(within seconds: TimeInterval) -> Bool {
    let deadline = BoundedProcess.awakeUptime() + max(0, seconds)
    while true {
      guard isRootPresent, tracker.gitTheRootsEndReaches() != nil else { return true }
      guard BoundedProcess.awakeUptime() < deadline else { return false }
      usleep(useconds_t(min(Self.rootGitPoll, max(0.01, deadline - BoundedProcess.awakeUptime())) * 1_000_000))
      tracker.refresh(walkingRoot: isRootPresent)
      _ = tracker.noteGit()
    }
  }

  /// How a tree end treats `git` (lane-mark13 item 1, review-mark4 F1: a `git` under the owner's hook died 0.145 s into Rotate Anyway's end). Corc never stops git: not one the
  /// last scan saw, not one born after it, not one a SIGTERM trap runs, not one under a nested `claude`. So the end reads the tree again right before each signal it sends, and a
  /// wrong read leaves a process running: a leak, never a kill.
  public enum GitSparing: Sendable, Equatable {
    /// The tree is one target: the owner's Rotate Anyway ending a hook at the click. With a `git` anywhere in it, no signal goes at all, and the end is false: the click tries
    /// again at its next look. One found during the grace stops every further signal and the SIGKILL sweep, and the end is false.
    case wholeTree
    /// Each direct child of the root, with everything under it, is a target: retire, for every hook Rotate Anyway passed and every process a run at the mark stops. One with a
    /// `git` in it gets no signal from then on and runs on; the other targets end as before. The end is false while one of those runs. The root itself waits, up to
    /// `rootGitWaitLimit`, while a `git` runs in its group or its tree (lane-mark14 item 3), before any other target is signalled; if one still does, it is held, left running
    /// with every other target, and nothing of the tree is signalled (lane-mark16 item 2, `endReport`).
    case eachChild
  }

  /// `git` or one of its helpers, by its executable's name, as `ProtectedOperation.isGit` reads one. git's background helpers are told apart by their arguments
  /// (`GitBackgroundHelper`): every git rule of an end skips them.
  public static func isGit(name: String) -> Bool {
    name == "git" || name.hasPrefix("git-")
  }

  /// Polls until nothing is alive or `grace` has passed, on the real clock. It stops once it finds a `git` it may not go on past (`GitSparing.wholeTree`): it sends nothing more.
  private func waitForExit(within grace: TimeInterval) {
    let deadline = BoundedProcess.awakeUptime() + grace
    var nextRefresh = BoundedProcess.awakeUptime() + Self.graceRefreshInterval
    while tracker.isAnyAlive, BoundedProcess.awakeUptime() < deadline {
      usleep(useconds_t(Self.gracePollInterval * 1_000_000))
      guard BoundedProcess.awakeUptime() >= nextRefresh else { continue }
      nextRefresh = BoundedProcess.awakeUptime() + Self.graceRefreshInterval
      let found = tracker.refresh(walkingRoot: isRootPresent)
      guard tracker.noteGit() else { return }
      for identity in found where tracker.signal(identity, SIGTERM) { terminated.insert(identity.pid) }
    }
  }

  /// `root`: false leaves the root out (`EndReport.isRootLeft`).
  private func signalTree(_ signal: Int32, root: Bool = true) {
    if root { signalRoot(signal) }
    let signalled = tracker.signalDescendants(signal)
    if signal == SIGTERM { terminated.formUnion(signalled) }
  }

  /// The root by its pid, only while that pid has the root's start time (a zombie still does).
  private func signalRoot(_ signal: Int32) {
    guard isRootPresent else { return }
    kill(root.pid, signal)
  }

  private var isRootPresent: Bool {
    ProcessStartIdentity.read(pid: root.pid).map(root.isSameProcess) ?? false
  }
}
