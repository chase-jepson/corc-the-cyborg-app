import Foundation

/// One process for good: its pid plus its kernel start time in microseconds since 1970
/// (`pbi_start_tvsec`, `pbi_start_tvusec`). A pid that another process reuses comes with a new start
/// time. The fields of `CommandOSShell.ProcessStartIdentity` without the group id, so this package needs
/// no process code; the App converts.
public struct AgentProcessIdentity: Hashable, Sendable, Codable {
  public let pid: Int32
  public let startMicroseconds: UInt64

  public init(pid: Int32, startMicroseconds: UInt64) {
    self.pid = pid
    self.startMicroseconds = startMicroseconds
  }
}

/// The agent panes this Corc owns, for the bridge's caller check (A12, A14): the bridge walks a
/// caller's parent chain from `LOCAL_PEERPID` and serves a call only when the claimed generation's pane
/// root is on that chain. Declared here so AgentBridgeCore (S5) can ask and the App side (I1c) can
/// answer without either package depending on the other.
public protocol AgentProcessDirectory: Sendable {
  /// The root process of `agent`'s pane, if this process owns a live pane — shown, or a staged
  /// successor — for exactly that generation; nil for an ended generation or an agent another process
  /// runs. Whether that generation may send (I3) is the journal's answer, not this one.
  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity?
}
