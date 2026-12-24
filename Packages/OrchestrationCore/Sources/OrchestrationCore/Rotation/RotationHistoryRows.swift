import AgentStateCore
import Foundation
import SessionAllocation

/// History (core-three §4 pane menu, I12): one row per generation of the agent — when it started, its
/// account and model, why it started and how it stands. Pure; the sheet draws the rows.
public enum RotationHistoryRows {
  public struct Row: Sendable, Equatable, Identifiable {
    public let generation: Generation
    public let title: String
    public let detail: String
    public let why: String
    public let state: String

    public var id: UInt64 { generation.rawValue }
  }

  /// Newest first. `time` formats a start time as the sheet shows it.
  public static func rows(
    _ lineage: AgentLineage, endedGenerations: Set<Generation> = [], time: (Date) -> String
  ) -> [Row] {
    lineage.generations.reversed().map { record in
      Row(
        generation: record.generation, title: "Session \(record.generation.rawValue)",
        detail: "\(time(record.startedAt)) · \(accountName(record.start.account)) · \(record.start.model)",
        why: why(record.start.reason, didTakeOver: record.status != .rolledBack),
        state: state(record, isActive: record.generation == lineage.activeGeneration,
                     knownEnded: endedGenerations.contains(record.generation)))
    }
  }

  public static func accountName(_ account: Subscription) -> String {
    let provider = account.provider == .claude ? "Claude" : "Codex"
    let workspace = account.workspace == .personal ? "Personal" : "Work"
    return "\(provider) \(workspace)"
  }

  /// `didTakeOver`: false beside "Didn't take over": a try that rolled back never took over (CX8d).
  static func why(_ reason: GenerationReason, didTakeOver: Bool = true) -> String {
    switch reason {
    case .launch: "Launched"
    case .relaunch: "Relaunched"
    case .rotation: didTakeOver ? "A fresh session took over from a handoff" : "A fresh session tried to take over from a handoff"
    case .failover: didTakeOver ? "Moved to another account from a handoff" : "Tried to move to another account from a handoff"
    }
  }

  static func state(_ record: GenerationRecord, isActive: Bool, knownEnded: Bool = false) -> String {
    if isActive { return "Running now" }
    switch record.status {
    case .candidate: return "Starting"
    case .active: return "Running now"
    case .superseded: return record.isRetired || knownEnded ? "Ended" : "Replaced; still ending"
    case .rolledBack: return "Didn't take over"
    }
  }
}
