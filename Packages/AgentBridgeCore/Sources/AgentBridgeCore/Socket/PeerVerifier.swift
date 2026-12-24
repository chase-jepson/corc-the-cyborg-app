import AgentStateCore
import Darwin
import Foundation

/// One process as the kernel reports it: its identity (pid + start time) and its parent.
public struct ProcessRecord: Sendable, Equatable {
  public let identity: AgentProcessIdentity
  public let parentPID: Int32

  public init(identity: AgentProcessIdentity, parentPID: Int32) {
    self.identity = identity
    self.parentPID = parentPID
  }
}

/// Reads process records; a fake in tests.
public protocol ProcessTable: Sendable {
  /// nil when the process is gone or can't be read.
  func record(of pid: Int32) -> ProcessRecord?
}

/// The kernel's process table (`proc_pidinfo`, `PROC_PIDTBSDINFO`). Start times are microseconds since
/// 1970, as `AgentProcessIdentity` defines them.
public struct LiveProcessTable: ProcessTable {
  public init() {}

  public func record(of pid: Int32) -> ProcessRecord? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let start = UInt64(info.pbi_start_tvsec) &* 1_000_000 &+ UInt64(info.pbi_start_tvusec)
    return ProcessRecord(
      identity: AgentProcessIdentity(pid: pid, startMicroseconds: start), parentPID: Int32(bitPattern: info.pbi_ppid))
  }
}

/// Who may speak for an agent on the bridge (plan §3.9, A12, I3, S5 #4). The request names an agent
/// generation; that is only a claim. The caller is the socket peer (`LOCAL_PEERPID`), and the claim
/// holds only when the claimed generation's pane root — from this Corc's own panes
/// (`AgentProcessDirectory`) — is the peer or one of its ancestors. A helper in A's tree claiming B is
/// refused; so is any agent this Corc does not run (A14). There is no key file: the MCP config,
/// env included, sits in Claude's argv where every process can read it.
public struct PeerVerifier: Sendable {
  /// Deeper trees than this are refused rather than walked.
  public static let maximumDepth = 64

  public enum Verdict: Sendable, Equatable {
    case verified
    /// This Corc runs no live pane for the claimed generation.
    case notThisCommandOSsSession
    /// The peer is not in the claimed generation's process tree.
    case notInTree
    /// The peer or an ancestor could not be read (it ended).
    case processGone
    /// A pid on the way up belongs to a process newer than the one below it, or than the connection:
    /// the pid was reused, so the chain proves nothing.
    case pidReused
  }

  public let directory: any AgentProcessDirectory
  public let processes: any ProcessTable

  public init(directory: any AgentProcessDirectory, processes: any ProcessTable = LiveProcessTable()) {
    self.directory = directory
    self.processes = processes
  }

  /// `peer` connected at `connectedAt` (microseconds since 1970) and claims `claimed`.
  public func verify(peer: Int32, connectedAt: UInt64, claimed: AgentRef) async -> Verdict {
    guard let root = await directory.paneRoot(of: claimed) else { return .notThisCommandOSsSession }
    return walk(from: peer, notAfter: connectedAt, to: root)
  }

  /// Walks parent links from `peer` until it meets `root`. Each process must have started no later
  /// than the one below it (and the peer no later than its connection).
  func walk(from peer: Int32, notAfter connectedAt: UInt64, to root: AgentProcessIdentity) -> Verdict {
    var pid = peer
    var newestAllowed = connectedAt
    for _ in 0..<Self.maximumDepth {
      guard let record = processes.record(of: pid) else { return .processGone }
      guard record.identity.startMicroseconds <= newestAllowed else { return .pidReused }
      if record.identity == root { return .verified }
      guard record.parentPID > 1, record.parentPID != pid else { return .notInTree }
      newestAllowed = record.identity.startMicroseconds
      pid = record.parentPID
    }
    return .notInTree
  }
}
