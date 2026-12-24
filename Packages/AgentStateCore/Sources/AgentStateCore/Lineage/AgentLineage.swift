import Foundation

/// Where one generation stands.
public enum GenerationStatus: String, Sendable, Equatable {
  /// A rotation or failover successor before cutover.
  case candidate
  /// The one generation that holds the agent's authority, cell and messages (I1).
  case active
  /// Was active; a won cutover or a relaunch moved the agent on.
  case superseded
  /// A successor whose rotation ended before cutover.
  case rolledBack
}

/// One generation in an agent's history.
public struct GenerationRecord: Sendable, Equatable {
  public let start: GenerationStart
  public let startedAt: Date
  /// The generation that was active when this one started; nil for the first.
  public let predecessor: Generation?
  public internal(set) var status: GenerationStatus
  public internal(set) var conversation: ConversationID?
  public internal(set) var process: AgentProcessIdentity?
  public internal(set) var retiredAt: Date?

  public var generation: Generation { start.generation }
  public var isRetired: Bool { retiredAt != nil }
}

/// A rotation (or failover) that has begun and not yet won its cutover or rolled back.
public struct RotationInFlight: Sendable, Equatable {
  public let predecessor: Generation
  public internal(set) var successor: Generation?
  /// The last phase recorded, by SessionRotation's name.
  public internal(set) var phase: String?
  public let since: Date
}

/// An agent's history folded from its lineage journal (plan §3.2): the journal is the truth for the
/// active generation, and the descriptor is rebuilt from it at launch. `revision` is the journal
/// revision this was folded through — the `expectedRevision` of the next append, so a cutover is a CAS.
public struct AgentLineage: Sendable, Equatable {
  public internal(set) var revision: UInt64
  /// Every generation, in start order.
  public internal(set) var generations: [GenerationRecord]
  public internal(set) var activeGeneration: Generation?
  public internal(set) var rotation: RotationInFlight?

  public static let empty = AgentLineage(revision: 0, generations: [], activeGeneration: nil, rotation: nil)

  /// The active generation's record.
  public var active: GenerationRecord? { activeGeneration.flatMap(record(of:)) }

  public func record(of generation: Generation) -> GenerationRecord? {
    generations.first { $0.generation == generation }
  }

  public var highestGeneration: Generation? { generations.last?.generation }

  /// The number the next generation must take: the highest so far + 1, or 1.
  public func nextGeneration() throws -> Generation {
    try highestGeneration?.next() ?? .first
  }

  /// Generations that are no longer active but not recorded as ended, so their process may still run:
  /// a predecessor after a won cutover or a relaunch, and a rolled-back successor. Launch recovery ends
  /// each by its saved process identity, then records `retired` (I8).
  public var awaitingRetirement: [GenerationRecord] {
    generations.filter { !$0.isRetired && ($0.status == .superseded || $0.status == .rolledBack) }
  }
}
