import AgentStateCore
import CommandOSShell
import Foundation
import OSLog

/// The CLI process behind each agent pane this Corc runs — shown or staged — for two jobs:
/// - the bridge's caller check (A12, A14): `root(of:)` names the pane root of exactly one generation,
///   and only while that process runs;
/// - retiring by signal (A8, I19): `end(_:)` sends SIGTERM to the pane's tree, waits up to 3 s, then
///   sweeps it with SIGKILL by pid and start time (`TrackedProcessTree`). Nothing here can write to a
///   pane: retiring never types.
///
/// Each pane's tree is looked at every `refreshInterval` from its spawn, so a descendant that leaves
/// the CLI's group and then loses its parent (an MCP server of a Codex that is shutting down) is still
/// on record when the pane retires.
public final class AgentPaneProcesses: @unchecked Sendable {
  /// SIGTERM to SIGKILL (A8).
  public static let retireGrace: TimeInterval = 3
  public static let defaultRefreshInterval: TimeInterval = 1

  private struct Entry {
    let agent: AgentRef
    let tree: TrackedProcessTree
    /// A retirement has begun: the timer leaves the tree to it.
    var isEnding = false
  }

  private let lock = NSLock()
  private var entries: [UUID: Entry] = [:]
  private let grace: TimeInterval
  private let rootGitWait: TimeInterval
  private let refreshInterval: TimeInterval?
  private let closeWait: HeldRootWait
  private let refreshQueue = DispatchQueue(label: "CommandOS.agent-pane-processes", qos: .utility)
  private var timer: DispatchSourceTimer?
  /// How many ends ran on a thread of their own (`onOwnThread`): a pin for the close's quiet looks, which start none (lane-mark15 item 1 (d)).
  private let ownThreads = ThreadCount()

  /// `refreshInterval` nil: no timer (tests call `refreshAll`). `rootGitWait`: how long a retire waits for a `git` its CLI's end would reach (`TrackedProcessTree.rootGitWaitLimit`;
  /// tests give a short one). `closeWait`: how the close of a pane whose CLI is held for a `git` looks again (`endKeepingGit`; tests give a clock of their own).
  public init(
    grace: TimeInterval = retireGrace, refreshInterval: TimeInterval? = defaultRefreshInterval, rootGitWait: TimeInterval = TrackedProcessTree.rootGitWaitLimit,
    closeWait: HeldRootWait = HeldRootWait()
  ) {
    self.grace = grace
    self.rootGitWait = rootGitWait
    self.refreshInterval = refreshInterval
    self.closeWait = closeWait
  }

  /// How `endKeepingGit` looks again at a CLI held for a `git`: every `poll`, with no back-off (lane-mark16 item 1, review-mark6 R9 F1: with looks 1, 2, 4 … 30 s apart, a CLI
  /// left running ran on for up to 30 s after its `git` ended, and a fresh one ran its kickoff turn in that time). After `limit` (the sum of its waits) it writes one line to
  /// the system log (`log`) and looks on (lane-mark16 item 3): the limit ends only that line.
  public struct HeldRootWait: Sendable {
    public static let defaultLimit: TimeInterval = 15 * 60
    /// As often as retire's own wait for that `git` looks (`TrackedProcessTree.rootGitPoll`), so the CLI ends within about a second of it.
    public static let defaultPoll: TimeInterval = TrackedProcessTree.rootGitPoll

    public let limit: TimeInterval
    public let poll: TimeInterval
    public let sleep: @Sendable (TimeInterval) async -> Void
    public let log: @Sendable (String) -> Void

    public init(
      limit: TimeInterval = defaultLimit, poll: TimeInterval = defaultPoll,
      sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) },
      log: @escaping @Sendable (String) -> Void = { Logger(subsystem: "dev.commandos.app", category: "rotation").notice("\($0, privacy: .public)") }
    ) {
      self.limit = limit
      self.poll = poll
      self.sleep = sleep
      self.log = log
    }
  }

  /// How many ends have run on a thread of their own so far.
  var ownThreadCount: Int { ownThreads.value }

  deinit {
    timer?.cancel()
  }

  /// Records pane `paneID`'s root process (read at spawn) for `agent`, and starts watching its tree.
  /// True when it is on record for that pane and agent — also when it already was (a repeat is
  /// harmless). Refused (false), and nothing changes, when that process is on record for another pane
  /// or another generation — an identity two generations claim is no identity, so the second claim is
  /// never recorded, and no retirement of the second claimant ends it (S3) — or when the pane is on
  /// record with another process.
  @discardableResult
  public func track(paneID: UUID, agent: AgentRef, root: AgentProcessIdentity) -> Bool {
    let isTracked = lock.withLock { () -> Bool in
      let holder = entries.first { $0.value.tree.root.pid == root.pid && $0.value.tree.root.startMicroseconds == root.startMicroseconds }
      if let holder { return holder.key == paneID && holder.value.agent == agent }
      guard entries[paneID] == nil else { return false }
      let tree = TrackedProcessTree(
        root: ProcessStartIdentity(pid: root.pid, processGroupID: root.pid, startMicroseconds: root.startMicroseconds))
      entries[paneID] = Entry(agent: agent, tree: tree)
      return true
    }
    if isTracked { startTimerIfNeeded() }
    return isTracked
  }

  /// The pane is closed and gone from the registry: nothing about it is answered any more.
  public func forget(_ paneID: UUID) {
    lock.withLock { _ = entries.removeValue(forKey: paneID) }
  }

  /// The root of `agent`'s pane — that exact generation — while its process runs and is still itself;
  /// nil for an ended generation, an untracked one, or a process another generation holds.
  public func root(of agent: AgentRef) -> AgentProcessIdentity? {
    let trees = lock.withLock { entries.values.filter { $0.agent == agent }.map(\.tree) }
    guard trees.count == 1, let tree = trees.first, tree.isRootRunning else { return nil }
    return AgentProcessIdentity(pid: tree.root.pid, startMicroseconds: tree.root.startMicroseconds)
  }

  /// The pane that runs exactly `agent` (that generation), shown or staged; nil when none is tracked.
  public func paneID(of agent: AgentRef) -> UUID? {
    lock.withLock { entries.first { $0.value.agent == agent }?.key }
  }

  /// The agent and generation pane `paneID` runs, until the pane is forgotten — also after its own
  /// record left the tracker (a replaced predecessor).
  public func agent(ofPane paneID: UUID) -> AgentRef? {
    lock.withLock { entries[paneID]?.agent }
  }

  /// Pane `paneID`'s root as read at spawn; nil when it is not tracked.
  public func root(ofPane paneID: UUID) -> AgentProcessIdentity? {
    lock.withLock { entries[paneID] }.map { AgentProcessIdentity(pid: $0.tree.root.pid, startMicroseconds: $0.tree.root.startMicroseconds) }
  }

  /// Looks at every live tree once (the timer's tick).
  public func refreshAll() {
    let trees = lock.withLock { entries.values.filter { !$0.isEnding }.map(\.tree) }
    for tree in trees where tree.isAnyAlive { tree.refresh() }
  }

  /// SIGTERM → up to the grace → the SIGKILL sweep of pane `paneID`'s tracked tree (A8). A call while
  /// one runs waits for it (the tree ends one retirement at a time), then finds nothing left to signal.
  /// True when nothing of the tree is left alive (also when it was gone already); false for a pane this
  /// does not track.
  ///
  /// `sparing`: descendants that left the CLI's tree and are never ended here (lane-mark10 item 6, lane-mark12 item 2: `ProtectedOperationScan.sparedOrphans`). `neverGit`: how
  /// the end treats a `git` in the tree (lane-mark13 item 1, `TrackedProcessTree.GitSparing`); retire leaves each direct child of the CLI with one in it alone.
  public func end(
    _ paneID: UUID, sparing: [ProcessStartIdentity] = [], neverGit: TrackedProcessTree.GitSparing? = nil, rootGitWait: TimeInterval? = nil
  ) async -> Bool {
    await endReport(paneID, sparing: sparing, neverGit: neverGit, rootGitWait: rootGitWait).isEnded
  }

  /// `end(_:sparing:neverGit:)`, with what it did (lane-mark14 items 3 and 5): what it left running for a `git`, and whether that is the CLI itself. A pane this does not track
  /// reports not ended, with nothing left. `rootGitWait`: this end's wait for a `git` the CLI's end would reach; nil: this tracker's own.
  public func endReport(
    _ paneID: UUID, sparing: [ProcessStartIdentity] = [], neverGit: TrackedProcessTree.GitSparing? = nil, rootGitWait: TimeInterval? = nil
  ) async -> TrackedProcessTree.EndReport {
    let tree = lock.withLock { () -> TrackedProcessTree? in
      entries[paneID]?.isEnding = true
      return entries[paneID]?.tree
    }
    guard let tree else { return TrackedProcessTree.EndReport(isEnded: false) }
    let (grace, rootGitWait) = (self.grace, rootGitWait ?? self.rootGitWait)
    ownThreads.add()
    return await Self.onOwnThread { tree.endReport(grace: grace, sparing: sparing, neverGit: neverGit, rootGitWait: rootGitWait) }
  }

  /// Whether pane `paneID`'s CLI itself still runs: same pid and start time, and not a zombie. False for a pane this does not track.
  public func isRootRunning(ofPane paneID: UUID) -> Bool {
    lock.withLock { entries[paneID]?.tree }?.isRootRunning ?? false
  }

  /// The launched root of this exact pane and generation still runs with its saved start time.
  /// Copy the tree under the tracker lock, then release it before reading the kernel. Discovery
  /// uses this off main; no monitor lock is involved in either read.
  public func isRootRunning(ofPane paneID: UUID, agent: AgentRef, root: AgentProcessIdentity) -> Bool {
    let tree = lock.withLock { () -> TrackedProcessTree? in
      guard let entry = entries[paneID], entry.agent == agent,
        entry.tree.root.pid == root.pid, entry.tree.root.startMicroseconds == root.startMicroseconds
      else { return nil }
      return entry.tree
    }
    guard let tree, tree.isRootRunning else { return false }
    return lock.withLock { entries[paneID]?.tree === tree && entries[paneID]?.agent == agent }
  }

  /// lane-mark14 items 3 and 6 (the App's close of a retired predecessor, a discard of a fresh session): ends pane `paneID`'s tree as retire does — never a `git`, and every
  /// orphan spared, which the rotation's own retire decides. While the CLI itself is held for a `git` in its group or tree (left running, with nothing of it signalled:
  /// `TrackedProcessTree.endReport`), the pane's own teardown must not run: it signals the CLI's whole group, and closing its terminal hangs up a `git` there. A leak while that
  /// `git` runs, never a kill.
  ///
  /// lane-mark15 item 1 (d) (review-mark5 R8 F1: the loop never ended while git's fsmonitor daemon lived, and each pass signalled the CLI's targets again on a new thread): the
  /// first end holds the CLI; after it, this task looks again quietly (`lookAtTheHeldRoot`: no signal to any target, no thread), every `HeldRootWait.poll` (0.5 s, lane-mark16
  /// item 1). Once no `git` runs, one more end finishes the tree, so the CLI ends within about a second of its `git`.
  ///
  /// lane-mark16 item 3 (review-mark6 R9 F3: past the cap the close stopped looking, and a CLI held then lived on for good, with its jobs): past `HeldRootWait.limit` (15
  /// minutes) it writes one line to the system log and looks on, so a CLI held for a `git` of hours still ends within about a second of that `git`. It returns only once the
  /// tree has ended (or is no longer tracked): until then its caller holds the pane, so the app's quit finds it (`LiveSessionRegistries.shutDownAll` reaches a detached pane only
  /// while something holds it) and ends it, as it ends every pane.
  public func endKeepingGit(_ paneID: UUID) async {
    var report = await endReport(paneID, sparing: orphans(ofPane: paneID).map(\.process), neverGit: .eachChild)
    var waited: TimeInterval = 0
    var hasLoggedTheLimit = false
    while report.isRootLeft {
      if waited >= closeWait.limit, !hasLoggedTheLimit {
        hasLoggedTheLimit = true
        let gits = report.gits.sorted { $0.key < $1.key }.map { "\($0.value) (pid \($0.key))" }.joined(separator: ", ")
        let cli = root(ofPane: paneID).map { " (pid \($0.pid))" } ?? ""
        closeWait.log(
          "Corc: a replaced session's CLI\(cli) has waited \(Int(closeWait.limit / 60)) minutes for \(gits) to end. It stays running, its pane open, and ends once that git ends.")
      }
      await closeWait.sleep(closeWait.poll)
      waited += closeWait.poll
      guard let tree = lock.withLock({ entries[paneID]?.tree }) else { return }
      guard tree.lookAtTheHeldRoot() == .noGit else { continue }
      report = await endReport(paneID, sparing: orphans(ofPane: paneID).map(\.process), neverGit: .eachChild)
    }
  }

  /// The descendants of pane `paneID`'s CLI that still run but have left its tree, each with the CLI's direct child it came under (lane-mark10 item 6). None for a pane this does not
  /// track.
  public func orphans(ofPane paneID: UUID) -> [TrackedProcessTree.Orphan] {
    lock.withLock { entries[paneID]?.tree }?.orphans ?? []
  }

  /// Launch recovery's survivor (I8): ends the process with this identity, and what descends from it
  /// now, by the same path — only while that pid still has this start time. True when no such process
  /// runs any more.
  ///
  /// `neverGit`: the owner's Rotate Anyway ending a hook at the click passes `.wholeTree` (lane-mark13 item 1): with a `git` anywhere in the hook's tree, nothing is signalled
  /// and the end is false, and one that starts during the grace stops every further signal.
  public func end(process: AgentProcessIdentity, neverGit: TrackedProcessTree.GitSparing? = nil) async -> Bool {
    let root = ProcessStartIdentity(pid: process.pid, processGroupID: process.pid, startMicroseconds: process.startMicroseconds)
    // Gone, or the pid names another process now: nothing of ours runs, and nothing is signalled.
    guard root.isStillPresent else { return true }
    let tree = TrackedProcessTree(root: root)
    let grace = self.grace
    return await Self.onOwnThread { tree.end(grace: grace, neverGit: neverGit) }
  }

  /// Rotate Anyway's end of a Stop-phase hook (`RotationSessionControl.endHook(_:)`): as `end(process:neverGit: .wholeTree)`, but true only when the hook still ran as the end
  /// began and nothing of it runs now (lane-mark16, headed-mark7 R4: the done note names the hooks Corc ended, and only what Corc really signalled while it ran). One that has
  /// ended already gets no signal, and reads false: the coordinator's next look no longer lists it. The read and the first signal are separate calls, microseconds apart.
  public func endHook(process: AgentProcessIdentity) async -> Bool {
    let root = ProcessStartIdentity(pid: process.pid, processGroupID: process.pid, startMicroseconds: process.startMicroseconds)
    let tree = TrackedProcessTree(root: root)
    guard tree.isRootRunning else { return false }
    let grace = self.grace
    return await Self.onOwnThread { tree.end(grace: grace, neverGit: .wholeTree) }
  }

  /// A retirement blocks for up to the grace and the sweep: on a thread of its own, never the pool's.
  private static func onOwnThread<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread { continuation.resume(returning: body()) }
    }
  }

  /// A count read and bumped from any thread.
  private final class ThreadCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
  }

  private func startTimerIfNeeded() {
    guard let refreshInterval else { return }
    lock.withLock {
      guard timer == nil else { return }
      let timer = DispatchSource.makeTimerSource(queue: refreshQueue)
      timer.schedule(deadline: .now() + refreshInterval, repeating: refreshInterval, leeway: .milliseconds(200))
      timer.setEventHandler { [weak self] in self?.refreshAll() }
      timer.resume()
      self.timer = timer
    }
  }
}
