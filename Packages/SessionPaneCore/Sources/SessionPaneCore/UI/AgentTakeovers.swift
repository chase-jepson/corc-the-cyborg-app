import AgentStateCore

/// How many times a fresh session took over an agent (core-three §4 "↻ 2"): its rotation and failover
/// generations that won their cutover. A successor still waiting for its cutover, or rolled back, never
/// counts; a relaunch resumes the same conversation and is no takeover.
public enum AgentTakeovers {
  public static func count(in lineage: AgentLineage) -> Int {
    lineage.generations.filter { record in
      let isSuccessor = record.start.reason == .rotation || record.start.reason == .failover
      return isSuccessor && (record.status == .active || record.status == .superseded)
    }.count
  }
}
