import Foundation

/// The in-memory conformer, for tests. An `actor`, so each append's head check and insert run as one
/// step: two concurrent appends at the same `expectedRevision` cannot both win. Not durable.
public actor InMemoryEventJournal: EventJournal {
  private var streams: [JournalStream: [EventRecord]] = [:]
  private var appliedCommands: [JournalStream: [UUID: ClosedRange<UInt64>]] = [:]

  public init() {}

  @discardableResult
  public func append(
    stream: JournalStream,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) async throws -> ClosedRange<UInt64> {
    try JournalLimits.check(events)
    // Idempotent replay: a commandID the stream already holds adds nothing and returns its range —
    // for the same events only.
    if let existing = appliedCommands[stream]?[commandID] {
      let held = (streams[stream] ?? []).filter { existing.contains($0.revision) }.map(\.payload)
      guard held == events else { throw JournalError.commandReused }
      return existing
    }

    let records = streams[stream] ?? []
    let head = records.last?.revision ?? 0
    guard head == expectedRevision else {
      throw JournalError.revisionConflict(expected: expectedRevision, actual: head)
    }
    let added = events.enumerated().map { offset, payload in
      EventRecord(stream: stream, revision: head + 1 + UInt64(offset), commandID: commandID, payload: payload)
    }
    let assigned = (head + 1)...(head + UInt64(events.count))
    streams[stream] = records + added
    appliedCommands[stream, default: [:]][commandID] = assigned
    return assigned
  }

  public func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    (streams[stream] ?? []).filter { $0.revision > revision }
  }

  public func head(of stream: JournalStream) async throws -> UInt64 {
    streams[stream]?.last?.revision ?? 0
  }
}
