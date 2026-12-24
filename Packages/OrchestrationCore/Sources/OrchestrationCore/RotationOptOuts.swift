import AgentStateCore
import Foundation
import SessionPaneCore

/// "Don't Rotate This Session" for the agents this run knows (P1-Q2, review-i1a LOW-5). It fails
/// closed: until the saved sessions are read, and whenever they can't be, every agent counts as opted
/// out — rotation never runs on an agent Chase opted out just because a file couldn't be read.
public struct RotationOptOuts: Sendable, Equatable {
  private var agents: Set<AgentID>
  /// Why the saved sessions couldn't be read; nil once they were.
  public private(set) var unreadable: String?

  public static let notReadYet = RotationOptOuts(
    agents: [], unreadable: "Corc hasn't read the saved sessions yet.")

  private init(agents: Set<AgentID>, unreadable: String?) {
    self.agents = agents
    self.unreadable = unreadable
  }

  /// The opt-outs the saved sessions hold; every agent when `load` throws.
  public static func reading(_ load: () throws -> [AgentSessionDescriptor]) -> RotationOptOuts {
    do {
      return RotationOptOuts(agents: Set(try load().filter(\.rotationOptOut).map(\.agentID)), unreadable: nil)
    } catch {
      return RotationOptOuts(
        agents: [], unreadable: "Corc can't read the saved sessions (\(error)), so no session rotates on its own.")
    }
  }

  public func contains(_ agent: AgentID) -> Bool {
    unreadable != nil || agents.contains(agent)
  }

  /// After a save of `optOut` for `agent` succeeded.
  public func setting(_ optOut: Bool, agent: AgentID) -> RotationOptOuts {
    var copy = self
    if optOut { copy.agents.insert(agent) } else { copy.agents.remove(agent) }
    return copy
  }

  /// `new` is the new agent a relaunch made of `old`'s entry (a retired generation, or an agent already
  /// live here): it takes `old`'s opt-out, as its saved entry does.
  public func carrying(from old: AgentID, to new: AgentID) -> RotationOptOuts {
    agents.contains(old) ? setting(true, agent: new) : self
  }
}
