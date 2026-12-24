import Foundation

/// An agent's lineage on its journal's `lineage` stream: load it, and append events that are checked
/// against it first, at its revision (the CAS).
public struct LineageStore: Sendable {
  public let journal: any EventJournal

  public init(journal: any EventJournal) {
    self.journal = journal
  }

  /// The agent's lineage. Never throws: a journal that can't be read or folded comes back as
  /// `.unusable`, so the caller keeps the agent and turns its automation off (A23). `expectingHistory`:
  /// the descriptor says this agent has a journal (it was saved with one), so an empty one was lost —
  /// `.unusable(.missing)`, not a fresh start.
  public func load(expectingHistory: Bool = false) async -> LineageLoad {
    do {
      let records = try await journal.read(stream: .lineage, after: 0)
      guard !records.isEmpty else { return expectingHistory ? .unusable(.missing) : .empty }
      return .loaded(try AgentLineage.fold(records))
    } catch let error as JournalError {
      return .unusable(.journal(error))
    } catch let error as LineageError {
      return .unusable(.lineage(error))
    } catch {
      return .unusable(.other(String(describing: error)))
    }
  }

  /// Appends `events` as one write at `lineage.revision`, and returns the lineage with them.
  ///
  /// The events are folded onto `lineage` first, so one the fold would refuse is never written
  /// (`LineageError.inconsistent`). Another writer got there first → `JournalError.revisionConflict`:
  /// reload and decide again (a lost cutover).
  ///
  /// A `commandID` already in the journal is a replay when it holds the same changes — their times
  /// aside, since a retry after a crash stamps a new one. Nothing is written, and the journal's own
  /// lineage comes back, also when the caller reloaded since and the events no longer fit. Other
  /// changes under that id throw `JournalError.commandReused`. Anything else the journal holds past
  /// `lineage` besides exactly these events also brings back the journal's lineage.
  public func append(_ events: [LineageEvent], onto lineage: AgentLineage, commandID: UUID) async throws -> AgentLineage {
    let next: AgentLineage
    do {
      next = try events.reduce(lineage) { try $0.applying($1) }
    } catch let refusal as LineageError {
      guard let replayed = try await replay(of: events, commandID: commandID) else { throw refusal }
      return replayed
    }
    let payloads = try events.map { try $0.encoded() }
    let written: ClosedRange<UInt64>
    do {
      written = try await journal.append(
        stream: .lineage, expectedRevision: lineage.revision, commandID: commandID, events: payloads)
    } catch JournalError.commandReused {
      guard let replayed = try await replay(of: events, commandID: commandID) else { throw JournalError.commandReused }
      return replayed
    }
    let since = try await journal.read(stream: .lineage, after: lineage.revision)
    let isThisWrite = written.lowerBound == lineage.revision + 1 && written.upperBound == next.revision
    if isThisWrite, since.map(\.payload) == payloads { return next }
    return try AgentLineage.fold(try await journal.read(stream: .lineage, after: 0))
  }

  /// The journal's lineage when it already holds `commandID` with these changes (times aside); nil when
  /// it does not hold `commandID`. Throws `commandReused` when it holds other changes under it.
  private func replay(of events: [LineageEvent], commandID: UUID) async throws -> AgentLineage? {
    let records = try await journal.read(stream: .lineage, after: 0)
    let held = records.filter { $0.commandID == commandID }
    guard !held.isEmpty else { return nil }
    let heldChanges = try held.map { try LineageEvent.decode($0.payload, revision: $0.revision).change }
    guard heldChanges == events.map(\.change) else { throw JournalError.commandReused }
    return try AgentLineage.fold(records)
  }
}

/// What loading an agent's lineage found.
public enum LineageLoad: Sendable, Equatable {
  /// No events yet: a new agent, or one saved before descriptor v5, whose journal starts now. (An agent
  /// saved with a journal loads with `expectingHistory`, and an empty one is `.unusable(.missing)`.)
  case empty
  case loaded(AgentLineage)
  /// The journal can't be read or folded. The agent stays; automation is off for it, and the problem
  /// says why (A23).
  case unusable(LineageProblem)

  public var lineage: AgentLineage? {
    if case .loaded(let lineage) = self { return lineage }
    return nil
  }
}

/// Why an agent's lineage can't be used.
public enum LineageProblem: Error, Equatable, Sendable, CustomStringConvertible {
  /// The descriptor says the agent had a journal, and it is empty or gone.
  case missing
  case journal(JournalError)
  case lineage(LineageError)
  case other(String)

  /// What the agent's pane says.
  public var description: String {
    "Corc can't read this agent's history (\(detail)). The agent stays, but automation is off for it."
  }

  public var detail: String {
    switch self {
    case .missing: "its history file is missing"
    case .journal(let error): error.description
    case .lineage(let error): error.description
    case .other(let reason): reason
    }
  }
}
