import Darwin
import Foundation

// ProcessTreeController — owned-tree teardown for Foundation Task 4 sub-task 4b.
//
// It records the identity of the session leader and every descendant the fixture reports up a side
// channel, then on Stop it: (1) enumerates the COMPLETE owned tree — the leader's process group UNION
// the ppid-descendant walk, so a child that `setsid()`s into a new session/group is still found;
// (2) authorizes each enumerated pid against its recorded identity (the binding triple pid +
// startTimeNanoseconds + executableFileID — fail closed on any mismatch); (3) refuses a walk-discovered
// stranger whose start time predates the leader; (4) escalates SIGHUP → SIGTERM → SIGKILL with bounded
// per-stage polling; (5) emits an explicit teardown report (per-pid terminating stage, survivors,
// refusals). It signals ONLY enumerated-and-authorized owned pids — never a process outside the tree.
//
// The `// MUTATION POINT (4b-Mn):` seams are the enumerated controls; each is caught by exactly one
// named test in ProcessTreeTests (see the mutation table in the evidence report).

/// A staged teardown signal. Ordered weakest-to-strongest; the escalation walks them in `allCases`
/// order.
public enum TeardownStage: String, Codable, Sendable, Equatable, CaseIterable {
  case sighup
  case sigterm
  case sigkill

  var signalNumber: Int32 {
    switch self {
    case .sighup: return SIGHUP
    case .sigterm: return SIGTERM
    case .sigkill: return SIGKILL
    }
  }
}

/// One process that teardown terminated, and the stage that ended it.
public struct TerminatedProcess: Codable, Sendable, Equatable {
  public let role: String
  public let identity: ProcessIdentity
  public let terminatingStage: TeardownStage
}

/// One process teardown REFUSED to signal, and why (fail-closed audit trail).
public struct SignalRefusal: Error, Codable, Sendable, Equatable {
  public let pid: pid_t
  public let reason: String

  public init(pid: pid_t, reason: String) {
    self.pid = pid
    self.reason = reason
  }
}

/// One process of an owned tree that teardown may signal, with the identity that authorizes it.
struct OwnedProcess {
  let pid: pid_t
  let role: String
  let identity: ProcessIdentity
}

/// The explicit teardown record. `survivors` MUST be empty for a clean stop; a non-empty list is the
/// honest failure signal, never suppressed.
public struct TeardownReport: Codable, Sendable, Equatable {
  public let sessionID: UUID
  public let terminated: [TerminatedProcess]
  public let survivors: [pid_t]
  public let refusals: [SignalRefusal]

  public init(sessionID: UUID, terminated: [TerminatedProcess], survivors: [pid_t], refusals: [SignalRefusal]) {
    self.sessionID = sessionID
    self.terminated = terminated
    self.survivors = survivors
    self.refusals = refusals
  }
}

public enum ProcessTreeControllerError: Error, Equatable, Sendable {
  case leaderIdentityUnavailable(pid_t)
}

public final class ProcessTreeController {
  /// Bounded per-stage poll budget. Start point is Herdr's 250 ms/stage (SIGHUP → SIGTERM → SIGKILL,
  /// polling `process_exists` between stages — see the prior-art doc). The slow-exiting-child fixture
  /// confirms 250 ms is enough for a process that ignores SIGHUP+SIGTERM to be reaped after SIGKILL;
  /// the rationale is recorded in the evidence report.
  public static let perStagePollBudgetMilliseconds = 250
  static let pollIntervalMilliseconds = 5
  /// Overall bounded wait for the final SIGKILL survivors to become reaped (ESRCH). Orphans reparent
  /// to launchd, which reaps immediately; this budget only absorbs that hand-off latency.
  public static let reapConfirmBudgetMilliseconds = 2_000

  public let sessionID: UUID
  public let leaderPID: pid_t
  private let leaderIdentity: ProcessIdentity
  /// The leader's session id, captured at init (before teardown). Used only by the M6 mutation seam
  /// (session-based escapee filtering) — the correct walk does not filter on it.
  private let leaderSessionID: pid_t
  /// Identities recorded at spawn (side-channel report) or at discovery, keyed by pid. Used to
  /// AUTHORIZE a signal; being recorded does NOT by itself make a pid owned (ownership is the
  /// enumeration below). This is the table keyed within one session — Global Constraint 24.
  private var recorded: [pid_t: (role: String, identity: ProcessIdentity)] = [:]

  /// Capture the leader's identity immediately (right after PTY spawn). Fail closed if it cannot be
  /// read — an unvalidatable leader must not anchor a teardown.
  /// Anchor on the leader's identity as read right after it exec'd — `PTYSession.execIdentity(waitingUpTo:)`.
  /// There is deliberately no init from a bare pid: `PTYSession.start()` returns before the child
  /// execs, so reading the pid then could record the forked copy of this process — before `setsid`,
  /// in THIS process's group — and the group walk would then reach this process's group.
  public init(sessionID: UUID, leaderIdentity identity: ProcessIdentity) {
    self.sessionID = sessionID
    self.leaderPID = identity.pid
    self.leaderIdentity = identity
    self.leaderSessionID = getsid(identity.pid)
    self.recorded[identity.pid] = (role: "leader", identity: identity)
  }

  /// Record a descendant reported up the side channel. Its identity is captured IMMEDIATELY on receipt
  /// (before the pid could exit and be reused), which becomes its reuse guard from that instant.
  /// Returns the captured identity, or nil if the pid was already gone.
  @discardableResult
  public func recordSpawnedProcess(role: String, pid: pid_t) -> ProcessIdentity? {
    guard let identity = ProcessIdentity.capture(pid: pid) else { return nil }
    recorded[pid] = (role: role, identity: identity)
    return identity
  }

  /// The recorded identity for a pid, if any (test/inspection aid).
  public func recordedIdentity(for pid: pid_t) -> ProcessIdentity? { recorded[pid]?.identity }

  /// Overwrite a recorded identity. Internal test support (reached via `@testable`) used to simulate a
  /// stale record after PID reuse — the stored start time no longer matches the live process, which
  /// the identity gate must refuse.
  func setRecordedIdentity(role: String, pid: pid_t, identity: ProcessIdentity) {
    recorded[pid] = (role: role, identity: identity)
  }

  // MARK: - Discovery-time authorization (stranger guard)

  /// Authorize a walk-discovered pid that has no recorded identity. Capture its identity at discovery;
  /// refuse it as a stranger if its start time PREDATES the leader (it existed before the session, so
  /// it cannot be ours). A pid younger than the leader is a legitimate descendant; the capture becomes
  /// its reuse guard. Returns the identity to signal, or a refusal reason.
  public func authorizeDiscovered(pid: pid_t) -> Result<ProcessIdentity, SignalRefusal> {
    guard let identity = ProcessIdentity.capture(pid: pid) else {
      return .failure(SignalRefusal(pid: pid, reason: "identity unreadable at discovery (fail closed)"))
    }
    // MUTATION POINT (4b-stranger): the discovery-time reuse guard. Dropping this check (always
    // authorize) lets a pid that predates the leader be signaled — caught by the stranger test.
    if identity.startTimeNanoseconds < leaderIdentity.startTimeNanoseconds {
      return .failure(SignalRefusal(
        pid: pid,
        reason: "stranger: start time predates the session leader"))
    }
    return .success(identity)
  }

  // MARK: - Stop

  public func stop() -> TeardownReport {
    // (0) A leader pid that is no longer ours (reaped, or recycled) means its group and ppid walk may
    // belong to strangers — an exited pane is often closed long after its leader was reaped. Signal
    // nothing, and say so.
    guard leaderIsStillOurs() else {
      return TeardownReport(
        sessionID: sessionID, terminated: [], survivors: [],
        refusals: [SignalRefusal(pid: leaderPID, reason: "leader gone or recycled: tree not read")])
    }

    // (1) Enumerate the owned tree; (2) authorize each owned pid → the set we may signal, with its role.
    let (authorized, refusals) = authorizedOwnedProcesses()

    // (3) Staged escalation over the authorized set.
    var alive = Set(authorized.map(\.pid))
    let roleByPID = Dictionary(authorized.map { ($0.pid, $0.role) }, uniquingKeysWith: { first, _ in first })
    let identityByPID = collectIdentities(for: alive)
    var terminated: [TerminatedProcess] = []

    // MUTATION POINT (4b-M3): the graceful ladder. Replacing `TeardownStage.allCases` with `[.sigkill]`
    // sends SIGKILL first with no SIGHUP/SIGTERM grace — caught by the staged-escalation test, which
    // asserts a prompt child terminates at the SIGHUP stage, not SIGKILL.
    for stage in TeardownStage.allCases {
      if alive.isEmpty { break }
      for pid in alive { kill(pid, stage.signalNumber) }
      let deadline = Self.nowMilliseconds() + Self.perStagePollBudgetMilliseconds
      while Self.nowMilliseconds() < deadline, !alive.isEmpty {
        for pid in alive where !Self.processIsAlive(pid) {
          alive.remove(pid)
          // MUTATION POINT (4b-M5): the per-stage report record. Dropping this append omits the stage a
          // pid died at, so the terminated set is incomplete — caught by the report-contract test.
          // (Scope note: the test proves the missing-append case. survivors is not separately mutated —
          // every teardown here legitimately ends with survivors empty, so no test could catch a
          // survivors:=[] fabrication; the guarantee that survivors is not silenced is by construction.)
          terminated.append(TerminatedProcess(
            role: roleByPID[pid] ?? "descendant",
            identity: identityByPID[pid] ?? ProcessIdentity.capture(pid: pid)
              ?? ProcessIdentity(pid: pid, processGroupID: -1, startTimeNanoseconds: 0, executableFileID: 0),
            terminatingStage: stage))
        }
        if alive.isEmpty { break }
        Self.sleepMilliseconds(Self.pollIntervalMilliseconds)
      }
    }

    // (4) Bounded confirmation that SIGKILL survivors became reaped (orphans → launchd → ESRCH).
    let reapDeadline = Self.nowMilliseconds() + Self.reapConfirmBudgetMilliseconds
    while Self.nowMilliseconds() < reapDeadline, !alive.isEmpty {
      for pid in alive where !Self.processIsAlive(pid) {
        alive.remove(pid)
        terminated.append(TerminatedProcess(
          role: roleByPID[pid] ?? "descendant",
          identity: identityByPID[pid] ?? ProcessIdentity(
            pid: pid, processGroupID: -1, startTimeNanoseconds: 0, executableFileID: 0),
          terminatingStage: .sigkill))
      }
      if alive.isEmpty { break }
      Self.sleepMilliseconds(Self.pollIntervalMilliseconds)
    }

    return TeardownReport(
      sessionID: sessionID,
      terminated: terminated,
      survivors: alive.sorted(),
      refusals: refusals)
  }

  /// The owned tree as it is right now — enumerated, then each pid authorized against its recorded
  /// identity (or the stranger guard, if walk-discovered). A pid already gone is simply absent.
  /// `acceptingSameProcess`: a recorded pid whose executable changed but whose pid + start time still
  /// match is the same process after `exec` (or a replaced binary) — authorized with its live identity.
  func authorizedOwnedProcesses(
    acceptingSameProcess: Bool = false
  ) -> (authorized: [OwnedProcess], refusals: [SignalRefusal]) {
    var refusals: [SignalRefusal] = []
    let ownedPIDs = enumerateOwned()
    var authorized: [OwnedProcess] = []
    for pid in ownedPIDs {
      if let record = recorded[pid] {
        // Recorded at spawn: re-read the live identity and require the binding triple to still match.
        guard let live = ProcessIdentity.capture(pid: pid) else { continue }  // already gone
        // MUTATION POINT (4b-M2): the identity gate. Skipping it (signal without re-validating) means a
        // recycled pid whose start time changed is signaled anyway — caught by the start-time-mutation
        // test.
        if record.identity.authorizesSignal(matching: live) {
          authorized.append(OwnedProcess(pid: pid, role: record.role, identity: record.identity))
        } else if acceptingSameProcess, record.identity.isSameProcess(as: live) {
          authorized.append(OwnedProcess(pid: pid, role: record.role, identity: live))
        } else {
          refusals.append(SignalRefusal(
            pid: pid,
            reason: "identity mismatch (pid reuse) for role \(record.role)"))
        }
      } else {
        // Walk-discovered, not reported: apply the stranger guard.
        switch authorizeDiscovered(pid: pid) {
        case .success(let identity):
          authorized.append(OwnedProcess(pid: pid, role: "descendant", identity: identity))
        case .failure(let refusal):
          refusals.append(refusal)
        }
      }
    }

    return (authorized, refusals)
  }

  /// Whether `leaderPID` still names the leader recorded at spawn: alive, or dead but not yet reaped (a
  /// zombie keeps its pid). Compares pid + start time only — enough to rule out a recycled pid, and
  /// still readable for a zombie. A reaped or recycled leader means its group and ppid walk may now
  /// belong to strangers.
  func leaderIsStillOurs() -> Bool {
    guard let recordedLeader = recorded[leaderPID]?.identity else { return false }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    // Third argument nonzero: the kernel returns a zombie's info only then (see `processIsAlive`).
    guard proc_pidinfo(leaderPID, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    let startNanoseconds =
      UInt64(info.pbi_start_tvsec) &* 1_000_000_000 &+ UInt64(info.pbi_start_tvusec) &* 1_000
    return startNanoseconds == recordedLeader.startTimeNanoseconds
  }

  // MARK: - Ownership enumeration

  /// The complete owned pid set: the leader's process group UNION the ppid-descendant walk from the
  /// leader. The union is what makes the setsid escapee reachable — it leaves the group but its ppid
  /// still chains to the leader.
  private func enumerateOwned() -> [pid_t] {
    let table = processTable()
    let groupMembers = processGroupMembers(table: table)
    // MUTATION POINT (4b-M1): the ownership model. Degrading to process-group-only (drop the
    // `.union(descendants)` — return `groupMembers` alone) lets the setsid escapee, which has left the
    // group, survive teardown — the spec's own rejection rule, caught by the escapee test.
    let descendants = descendantWalk(table: table)
    var owned = groupMembers.union(descendants)
    owned.insert(leaderPID)
    return owned.sorted()
  }

  /// Pids whose process group equals the leader's (recorded at init, before any teardown mutated it).
  private func processGroupMembers(table: [pid_t: ProcessNode]) -> Set<pid_t> {
    var members: Set<pid_t> = []
    for pid in table.keys where getpgid(pid) == leaderIdentity.processGroupID {
      members.insert(pid)
    }
    return members
  }

  /// Every descendant of the leader by ppid chain (BFS down from the leader). Catches the setsid
  /// escapee: `setsid()` changes session and group but NOT the parent pid, so the escapee is still a
  /// child of the leader in the ppid graph.
  private func descendantWalk(table: [pid_t: ProcessNode]) -> Set<pid_t> {
    // Children index: ppid → [pid].
    var childrenOf: [pid_t: [pid_t]] = [:]
    for (pid, node) in table { childrenOf[node.ppid, default: []].append(pid) }

    var found: Set<pid_t> = []
    // MUTATION POINT (4b-M4): the walk root. Rooting the walk at the leader's PARENT instead of the
    // leader sweeps in the leader's SIBLINGS — including the unrelated control process — which the
    // negative-control test proves must stay alive. (An older sibling is still refused by the stranger
    // guard; the younger control is not, so it would be signaled.)
    let root = leaderPID
    var queue = [root]
    while let current = queue.popLast() {
      for child in childrenOf[current] ?? [] where !found.contains(child) {
        // MUTATION POINT (4b-M6): the escapee reach. Skipping a child whose SESSION differs from the
        // leader's (`getsid(child) != leaderSid`) drops the setsid escapee from the walk while keeping
        // the walk otherwise intact — caught by the escapee test, distinct from the M1 group-only seam.
        found.insert(child)
        queue.append(child)
      }
    }
    return found
  }

  // MARK: - /proc-equivalent process table (proc_listpids + per-pid bsdinfo)

  private struct ProcessNode { let ppid: pid_t }

  private func processTable() -> [pid_t: ProcessNode] {
    var table: [pid_t: ProcessNode] = [:]
    for pid in allPIDs() {
      guard let ppid = parentPID(of: pid) else { continue }
      table[pid] = ProcessNode(ppid: ppid)
    }
    return table
  }

  private func allPIDs() -> [pid_t] {
    let allPidsSelector = Int32(1)  // PROC_ALL_PIDS
    let neededBytes = proc_listpids(UInt32(allPidsSelector), 0, nil, 0)
    guard neededBytes > 0 else { return [] }
    let capacity = Int(neededBytes) / MemoryLayout<pid_t>.size + 16
    var pids = [pid_t](repeating: 0, count: capacity)
    let writtenBytes = pids.withUnsafeMutableBytes { raw in
      proc_listpids(UInt32(allPidsSelector), 0, raw.baseAddress, Int32(raw.count))
    }
    guard writtenBytes > 0 else { return [] }
    let count = Int(writtenBytes) / MemoryLayout<pid_t>.size
    return pids.prefix(count).filter { $0 > 0 }
  }

  private func parentPID(of pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(bitPattern: info.pbi_ppid)
  }

  // MARK: - Small helpers

  private func collectIdentities(for pids: Set<pid_t>) -> [pid_t: ProcessIdentity] {
    var result: [pid_t: ProcessIdentity] = [:]
    for pid in pids {
      if let recordedIdentity = recorded[pid]?.identity {
        result[pid] = recordedIdentity
      } else if let live = ProcessIdentity.capture(pid: pid) {
        result[pid] = live
      }
    }
    return result
  }

  /// True while the pid is GENUINELY alive. A not-yet-reaped ZOMBIE is NOT alive — it is detected via
  /// `proc_pidinfo` (see below) and reported dead. `ESRCH` ⇒ gone; `EPERM` ⇒ alive (exists, no perm).
  static func processIsAlive(_ pid: pid_t) -> Bool {
    if kill(pid, 0) != 0 { return errno == EPERM }  // ESRCH → gone; EPERM → alive (exists, no signal perm)
    // The pid exists, but a ZOMBIE (dead, awaiting reap) is NOT alive. Detecting it makes the OBSERVED
    // teardown stage match the stage the killing signal took effect, rather than the later moment its
    // parent/launchd reaps it. CRITICAL: for a zombie the kernel only returns PROC_PIDTBSDINFO when the
    // third argument is NONZERO — with arg 0 it returns 0 for a zombie (empirically verified: arg 0 →
    // ret 0; arg 1 → ret 136 with pbi_status == SZOMB). A `proc_pidinfo` failure falls through to the
    // conservative "alive". The tests' `waitUntilGone` still confirms the eventual full reap (ESRCH).
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    if proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size, info.pbi_status == UInt32(SZOMB) {
      return false
    }
    return true
  }

  static func nowMilliseconds() -> Int {
    Int(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000)
  }

  static func sleepMilliseconds(_ milliseconds: Int) {
    usleep(useconds_t(milliseconds * 1_000))
  }
}
