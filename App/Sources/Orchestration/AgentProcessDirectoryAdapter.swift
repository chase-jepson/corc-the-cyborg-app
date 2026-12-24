import AgentStateCore
import Foundation
import OrchestrationCore

/// The App's answer to the bridge's caller check (core-three A12, A14; AgentStateCore's
/// `AgentProcessDirectory`, which AgentBridgeCore's `PeerVerifier` asks): the root process — pid and
/// kernel start time in microseconds, as `PROC_PIDTBSDINFO` gives them — of the agent pane this
/// Corc runs for exactly that generation, shown or staged, while that process runs. Each pane's
/// root is read at its spawn (`AgentLauncher.trackProcess`). Only this process's panes are here: another
/// Corc sharing the data folder runs no bridge (A14), and its agents are never this one's.
/// Whether the generation may send is the journal's answer (I3), not this one.
struct AgentProcessDirectoryAdapter: AgentProcessDirectory {
  let processes: AgentPaneProcesses

  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity? {
    processes.root(of: agent)
  }
}
