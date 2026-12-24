import Darwin
import Foundation

/// One process for good: its pid plus its kernel start time. A pid that another process reuses
/// comes with a new start time, so a check against this tells the two apart. The check (one
/// `proc_pidinfo` read) and the signal are separate calls, a few microseconds apart. What keeps the
/// signal from a stranger is that gap: a pid is handed out again only after the whole pid range
/// wraps, which cannot happen within it. A run saves its child's identity at spawn (plan A5), and
/// the launch sweep checks it before any kill.
public struct ProcessStartIdentity: Codable, Sendable, Hashable {
  public let pid: Int32
  /// Recorded, never compared: a process that calls setsid changes its group and stays itself.
  public let processGroupID: Int32
  /// Kernel start time in microseconds since 1970 (`pbi_start_tvsec`, `pbi_start_tvusec`).
  public let startMicroseconds: UInt64

  public init(pid: Int32, processGroupID: Int32, startMicroseconds: UInt64) {
    self.pid = pid
    self.processGroupID = processGroupID
    self.startMicroseconds = startMicroseconds
  }

  /// The process `pid` names now — alive, or a zombie not yet reaped — or nil when there is none.
  public static func read(pid: Int32) -> ProcessStartIdentity? {
    info(pid: pid).map { identity(pid: pid, $0) }
  }

  /// The process `pid` names now, only while its parent is `parent`: a pid listed as a child and read
  /// a moment later may name another process by then. Both come from one read of the kernel.
  public static func read(pid: Int32, parent: Int32) -> ProcessStartIdentity? {
    guard let info = info(pid: pid), Int32(bitPattern: info.pbi_ppid) == parent else { return nil }
    return identity(pid: pid, info)
  }

  private static func info(pid: Int32) -> proc_bsdinfo? {
    guard pid > 0 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    // Third argument nonzero: the kernel returns a zombie's info only then (TerminalCore measured it).
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return nil }
    return info
  }

  private static func identity(pid: Int32, _ info: proc_bsdinfo) -> ProcessStartIdentity {
    ProcessStartIdentity(
      pid: pid,
      processGroupID: Int32(bitPattern: info.pbi_pgid),
      startMicroseconds: UInt64(info.pbi_start_tvsec) &* 1_000_000 &+ UInt64(info.pbi_start_tvusec))
  }

  /// Same pid and same start time. The group id is not compared (see `processGroupID`).
  public func isSameProcess(as other: ProcessStartIdentity) -> Bool {
    pid == other.pid && startMicroseconds == other.startMicroseconds
  }

  /// This process still exists (running or a zombie) — not a stranger that reused its pid.
  public var isStillPresent: Bool {
    Self.read(pid: pid).map(isSameProcess) ?? false
  }

  /// This process has not exited yet: running or stopped, never a zombie. A zombie has run its last
  /// instruction, so it can start nothing more; it only holds its pid until it is reaped.
  var isAlive: Bool {
    guard let live = Self.readWithExit(pid: pid) else { return false }
    return isSameProcess(as: live.identity) && !live.hasExited
  }

  /// The process `pid` names now and whether it has exited (a zombie not yet reaped), both from one
  /// read; nil when there is none. A process whose effective user is not this app's is not readable
  /// either: the kernel answers EPERM (measured on macOS 27, also for a child running a setuid-root
  /// binary such as sudo), so it reads as none.
  static func readWithExit(pid: Int32) -> (identity: ProcessStartIdentity, hasExited: Bool)? {
    info(pid: pid).map { (identity(pid: pid, $0), $0.pbi_status == UInt32(SZOMB)) }
  }
}

/// The descendants of one spawned child, recorded with their start times while it runs, so a stop
/// reaches the ones that left its process group too (setsid or setpgid — Codex's MCP server does,
/// PB0 A5), even after their parent died and they were reparented. A recorded pid is signalled only
/// while its start time still matches.
struct ProcessTreeTracker {
  let root: ProcessStartIdentity
  private(set) var descendants: [Int32: ProcessStartIdentity]
  /// The root's direct child each recorded descendant came under, by the descendant's pid, as the walk that recorded it found it (lane-mark10 item 6): kept for as long as
  /// the descendant is on record, also once it has left the root's tree. A direct child is its own; none for one recorded under a descendant this tracker was handed.
  private(set) var origins: [Int32: ProcessStartIdentity] = [:]
  /// The executable name of each one's origin, read when that direct child was recorded (lane-mark12 item 13): kept beside `origins`, so an orphan of a hook shell (`sh`) keeps
  /// that class once the shell is gone. None when it couldn't be read.
  private(set) var originNames: [Int32: String] = [:]
  /// `ProcessTable.children(of:)`; tests hand in a listing taken a moment earlier.
  private let children: (Int32) -> [Int32]
  /// `ProcessTable.executableName(of:)`; tests hand in their own.
  private let name: (Int32) -> String?
  /// `ProcessTable.members(ofGroup:)`; tests hand in their own.
  private let groupMembers: (Int32) -> [Int32]?
  /// `GitBackgroundHelper.isHelper(pid:name:)`: git's fsmonitor and credential-cache daemons are no git work (lane-mark15 item 1); tests hand in their own.
  private let isHelper: (Int32, String) -> Bool
  /// How a tree end treats `git` now (lane-mark13 item 1); nil: as any process, as before. Set only for one end (`TrackedProcessTree.end`).
  var gitSparing: TrackedProcessTree.GitSparing?
  /// The recorded descendants that end leaves alone because a `git` runs in their target (`noteGit`), by pid: no signal of it reaches them from then on.
  private(set) var leftForGit: Set<Int32> = []
  /// Each `git` an end with a rule found, by pid, with its executable's name: what it left running for (`TrackedProcessTree.EndReport.gits`).
  private(set) var gitsSeen: [Int32: String] = [:]

  init(
    root: ProcessStartIdentity, recorded: [ProcessStartIdentity] = [],
    children: @escaping (Int32) -> [Int32] = { ProcessTable.children(of: $0) },
    name: @escaping (Int32) -> String? = { ProcessTable.executableName(of: $0) },
    groupMembers: @escaping (Int32) -> [Int32]? = { ProcessTable.members(ofGroup: $0) },
    isHelper: @escaping (Int32, String) -> Bool = { GitBackgroundHelper.isHelper(pid: $0, name: $1) }
  ) {
    self.root = root
    self.descendants = Dictionary(recorded.map { ($0.pid, $0) }) { first, _ in first }
    self.children = children
    self.name = name
    self.groupMembers = groupMembers
    self.isHelper = isHelper
  }

  /// The executable name of `pid` when it is git work: `git` or a `git-*` by name, and not one of git's background helpers (`GitBackgroundHelper`, lane-mark15 item 1). nil for
  /// anything else, and for one that can't be read.
  private func gitWorkName(of pid: Int32) -> String? {
    Self.gitWorkName(of: pid, name: name, isHelper: isHelper)
  }

  private static func gitWorkName(of pid: Int32, name: (Int32) -> String?, isHelper: (Int32, String) -> Bool) -> String? {
    guard let found = name(pid), TrackedProcessTree.isGit(name: found), !isHelper(pid, found) else { return nil }
    return found
  }

  /// Drops the recorded ones that are gone, then records every current child of the root and of each
  /// recorded descendant. Walk the root only while it is not reaped (`walkingRoot`): until then its
  /// pid is its own. Returns the ones recorded by this look, in the order found.
  ///
  /// A listed child is recorded even if its parent exits before it is read (a double fork does
  /// exactly that): the parent here is still running, so dropping it would lose the very escapee
  /// this watch is for. The pid was listed a moment ago, and a pid is reused only after the whole
  /// range wraps. (The launch sweep's walk does check the parent: its parents are stopped.)
  @discardableResult
  mutating func refresh(walkingRoot: Bool = true) -> [ProcessStartIdentity] {
    descendants = descendants.filter { _, recorded in recorded.isStillPresent }
    origins = origins.filter { descendants[$0.key] != nil }
    originNames = originNames.filter { descendants[$0.key] != nil }
    var queue = (walkingRoot ? [root.pid] : []) + Array(descendants.keys)
    var seen = Set(queue)
    var recorded: [ProcessStartIdentity] = []
    while let parent = queue.popLast() {
      for pid in children(parent) where !seen.contains(pid) {
        seen.insert(pid)
        guard let identity = ProcessStartIdentity.read(pid: pid) else { continue }
        if descendants[pid] == nil {
          descendants[pid] = identity
          origins[pid] = parent == root.pid ? identity : origins[parent]
          originNames[pid] = parent == root.pid ? name(pid) : originNames[parent]
          recorded.append(identity)
        }
        queue.append(pid)
      }
    }
    return recorded
  }

  /// The recorded descendants that still run but have left the root's tree, each with the root's direct child it came under (`origins`), nil when none was recorded (lane-mark10
  /// item 6). A process whose parent ended is reparented to launchd: the walk from the root no longer finds it. Bounded as the walk is: each pid once.
  func orphans(walkingRoot: Bool = true) -> [(process: ProcessStartIdentity, origin: ProcessStartIdentity?, originName: String?)] {
    var reachable: Set<Int32> = []
    var queue = walkingRoot ? [root.pid] : []
    while let parent = queue.popLast() {
      for pid in children(parent) where reachable.insert(pid).inserted { queue.append(pid) }
    }
    return descendants.values.filter { !reachable.contains($0.pid) && $0.isStillPresent }.sorted { $0.pid < $1.pid }
      .map { ($0, origins[$0.pid], originNames[$0.pid]) }
  }

  /// Looks for `git` in the tree, by its executable's name, right before the end signals (lane-mark13 item 1): after each look at the tree, before each signal and each SIGKILL
  /// pass. With `.wholeTree`, false when one runs anywhere in it, the root included: no signal may go. With `.eachChild`, each direct child of the root that has one under it is
  /// left alone with its whole tree from then on (`leftForGit`), and so is a `git` with no recorded origin, with what runs under it; false only when the root itself is one. Always
  /// true with no rule. The read and the signal are separate calls: a `git` born between them is the honest limit, microseconds wide. A `git` no look recorded, or one left off the
  /// record as spared, is out of this read: a group signal checks the group's members itself (`signalDescendants`, lane-mark14 item 2).
  mutating func noteGit() -> Bool {
    guard let gitSparing else { return true }
    if let rootName = gitWorkName(of: root.pid), root.isStillPresent {
      gitsSeen[root.pid] = rootName
      return false
    }
    let gits = descendants.values.compactMap { recorded -> (ProcessStartIdentity, String)? in
      guard let found = gitWorkName(of: recorded.pid), recorded.isStillPresent else { return nil }
      return (recorded, found)
    }
    for (git, found) in gits { gitsSeen[git.pid] = found }
    if gitSparing == .wholeTree, !gits.isEmpty { return false }
    for (git, _) in gits {
      if let origin = origins[git.pid] { leftOrigins.insert(origin.pid) } else { leftTops.insert(git.pid) }
    }
    // A target once left stays left for the whole end, also once its git is gone: what it starts next is walked into it, never signalled.
    leftForGit = leftOrigins.union(origins.filter { leftOrigins.contains($0.value.pid) }.map(\.key))
    for top in leftTops { leftForGit.formUnion(tree(under: top)) }
    return true
  }

  /// The direct children of the root left alone with their trees (`noteGit`), by pid, for the whole end.
  private var leftOrigins: Set<Int32> = []
  /// The `git`s with no recorded origin left alone with what runs under them, by pid, for the whole end.
  private var leftTops: Set<Int32> = []

  /// `pid` and every process under it now, each once.
  private func tree(under pid: Int32) -> Set<Int32> {
    var found: Set<Int32> = [pid]
    var queue = [pid]
    while let parent = queue.popLast() {
      for child in children(parent) where found.insert(child).inserted { queue.append(child) }
    }
    return found
  }

  /// Leaves `spared` off the record, by pid and start time: no signal of this tracker reaches them, and they count for nothing alive (lane-mark10 item 6).
  mutating func forget(_ spared: [ProcessStartIdentity]) {
    for process in spared where descendants[process.pid]?.isSameProcess(as: process) == true {
      descendants[process.pid] = nil
      origins[process.pid] = nil
      originNames[process.pid] = nil
    }
  }

  /// SIGKILL to the root (`signalRoot`, the caller's) and the recorded tree, pass after pass, until
  /// nothing in them is alive or `budget` has passed. A process that is inside fork() when a SIGKILL
  /// lands finishes the fork before it dies, and the new child joins the group after that kill went
  /// through it (fake CLIs left 30 s orphans this way, 2026-10-03); the next pass reaches it. Each pass
  /// looks at the tree again (the root only while `walkingRoot()` says it is not reaped), and signals a
  /// recorded pid only while its start time still matches. `afterPass` runs after each pass's kill,
  /// before the look for what is still alive. Timed on the real clock: a test that freezes a deadline
  /// clock must not make this loop endless.
  ///
  /// With a `git` rule (`gitSparing`), each pass looks for `git` before it signals (`noteGit`): one in the whole tree stops the sweep at once, with no SIGKILL (false); a target
  /// left for one gets none. True when the sweep ran to its end.
  @discardableResult
  mutating func killUntilNothingIsAlive(
    budget: TimeInterval, interval: TimeInterval, walkingRoot: () -> Bool = { true }, signalRoot: () -> Void,
    afterPass: () -> Void = {}
  ) -> Bool {
    let deadline = BoundedProcess.awakeUptime() + budget
    while true {
      refresh(walkingRoot: walkingRoot())
      guard noteGit() else { return false }
      signalRoot()
      signalDescendants(SIGKILL)
      afterPass()
      guard isAnyAlive, BoundedProcess.awakeUptime() < deadline else { return true }
      usleep(useconds_t(interval * 1_000_000))
    }
  }

  /// Signals each recorded descendant that is still the same process, and the group of each one
  /// that leads a group of its own. The root's group is the caller's to signal. Never one left for a `git` (`leftForGit`, lane-mark13 item 1).
  ///
  /// With a `git` rule, a group gets no signal while a `git` is among its members (lane-mark14 item 2, review-mark5 R5-A/B): its leader gets one by pid only. The group is read
  /// right before each group signal, by its members, whatever their parents: a `git` that left the leader's tree before any look recorded it, or one retire spares as an orphan,
  /// still takes a group signal. A group that can't be read gets none either.
  ///
  /// Returns the ones it signalled that had not exited yet (lane-mark15 item 3: the done note names only what retire ended).
  @discardableResult
  func signalDescendants(_ signal: Int32) -> Set<Int32> {
    var running: Set<Int32> = []
    for recorded in descendants.values where !leftForGit.contains(recorded.pid) {
      guard let live = ProcessStartIdentity.readWithExit(pid: recorded.pid), recorded.isSameProcess(as: live.identity) else {
        continue
      }
      kill(recorded.pid, signal)
      if !live.hasExited { running.insert(recorded.pid) }
      guard leadsAGroupOfItsOwn(live.identity), gitSparing == nil || git(inGroup: recorded.pid) == nil else { continue }
      killpg(recorded.pid, signal)
    }
    return running
  }

  /// A `git` among the members of process group `group` now; with a group that can't be read, the group itself stands for one (a leak, never a kill).
  func git(inGroup group: Int32) -> (pid: Int32, name: String)? {
    gitInGroup(group)
  }

  /// `git(inGroup:)` as a closure that holds no reference to this tracker: a sweep's root signal reads it while the sweep runs.
  var gitInGroup: (Int32) -> (pid: Int32, name: String)? {
    let members = groupMembers
    let name = self.name
    let isHelper = self.isHelper
    return { group in
      guard let listed = members(group) else { return (group, "git") }
      for member in listed {
        if let found = Self.gitWorkName(of: member, name: name, isHelper: isHelper) { return (member, found) }
      }
      return nil
    }
  }

  /// A `git` that the root's own end would reach (lane-mark14 item 3, review-mark5 R5-C): one in the root's process group, which the kernel hangs up when the root, a terminal's
  /// session leader, exits; or one anywhere in its recorded tree, which the CLI may end as it shuts down. Read after a look (`refresh`). Noted in `gitsSeen`. git's background
  /// helpers are no git work (lane-mark15 item 1): the hang-up ends them with the root. A group that can't be read stands for one, by its id.
  mutating func gitTheRootsEndReaches() -> (pid: Int32, name: String)? {
    guard let found = firstGitTheRootsEndReaches() else { return nil }
    gitsSeen[found.pid] = found.name
    return found
  }

  /// The first `git` in the root's group, else the first in its recorded tree (`gitTheRootsEndReaches`).
  private func firstGitTheRootsEndReaches() -> (pid: Int32, name: String)? {
    guard let listed = groupMembers(root.processGroupID) else { return (root.processGroupID, "git") }
    for member in listed {
      if let git = gitWorkName(of: member) { return (member, git) }
    }
    for recorded in descendants.values {
      if let git = gitWorkName(of: recorded.pid), recorded.isStillPresent { return (recorded.pid, git) }
    }
    return nil
  }

  /// One recorded descendant found by a look during an end gets the SIGTERM the others got, only while it is still that process and not left for a `git`. True when it was
  /// signalled before it had exited.
  @discardableResult
  func signal(_ identity: ProcessStartIdentity, _ signal: Int32) -> Bool {
    guard !leftForGit.contains(identity.pid), let live = ProcessStartIdentity.readWithExit(pid: identity.pid), live.identity.isSameProcess(as: identity) else { return false }
    kill(identity.pid, signal)
    return !live.hasExited
  }

  /// Ends one end's `git` rule: the next end starts with none left.
  mutating func endGitRule() {
    gitSparing = nil
    leftForGit = []
    gitsSeen = [:]
    leftOrigins = []
    leftTops = []
  }

  /// Whether something the tree's signals reach has not exited yet, so it can still fork: a member of
  /// the root's group, a recorded descendant, or a member of a group one of them leads. Zombies do not
  /// count: a group whose members are all zombies answers `killpg(_, 0)` with EPERM, not 0 (measured
  /// on macOS 27). Call only while the root is not reaped, as for `refresh`.
  var isAnyAlive: Bool {
    killpg(root.processGroupID, 0) == 0 || descendants.values.contains(where: isRecordedProcessAlive)
  }

  /// `isAnyAlive`, but for the recorded ones in `left` (lane-mark14 item 5: what an end left for a `git`); the root's group counts only with `countingRootsGroup`.
  func isAnyAlive(besides left: Set<Int32>, countingRootsGroup: Bool) -> Bool {
    (countingRootsGroup && killpg(root.processGroupID, 0) == 0) || descendants.values.contains { !left.contains($0.pid) && isRecordedProcessAlive($0) }
  }

  /// A recorded descendant that has not exited, or that is still the same process (a zombie holds
  /// its pid, and so its group id) and leads a group with a member that has not. One that has become
  /// another user (it ran sudo) can't be read, so it is not alive here, just as a group that answers
  /// EPERM is not: its start time can't be checked, so the sweep never signals it anyway.
  private func isRecordedProcessAlive(_ recorded: ProcessStartIdentity) -> Bool {
    guard let live = ProcessStartIdentity.readWithExit(pid: recorded.pid), recorded.isSameProcess(as: live.identity)
    else {
      return false
    }
    return !live.hasExited || (leadsAGroupOfItsOwn(live.identity) && killpg(recorded.pid, 0) == 0)
  }

  /// `live` leads a group, and not the root's: the caller signals the root's group.
  private func leadsAGroupOfItsOwn(_ live: ProcessStartIdentity) -> Bool {
    live.processGroupID == live.pid && live.pid != root.processGroupID
  }
}
