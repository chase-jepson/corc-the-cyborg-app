import Foundation

/// The optimistic-concurrency event journal (plan §3.7), pulled up from
/// `SessionRotation.ProofEventJournal` (S3 deletes that copy). Two conformers share one contract and
/// one conformance suite: `InMemoryEventJournal` for tests and `FileEventJournal` on disk.
///
/// `append` checks the stream head and inserts in one step, so two contenders appending at the same
/// `expectedRevision` cannot both win: the loser gets `JournalError.revisionConflict`. That is the CAS
/// the active-generation cutover (I1) and the message ledger lean on.
public protocol EventJournal: Sendable {
  /// Appends `events` to `stream` if its head equals `expectedRevision`, and returns the contiguous
  /// revisions they got. A `commandID` the stream already holds is an idempotent replay: nothing is
  /// added and the ORIGINAL range comes back, even if the head has moved since — but only for the same
  /// events, byte for byte; a reused `commandID` with other events throws `JournalError.commandReused`
  /// and adds nothing. A head mismatch throws `JournalError.revisionConflict(expected:actual:)` with
  /// the real head in `actual`.
  @discardableResult
  func append(
    stream: JournalStream,
    expectedRevision: UInt64,
    commandID: UUID,
    events: [Data]
  ) async throws -> ClosedRange<UInt64>

  /// The events with `revision > revision`, ascending, no gap, no duplicate.
  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord]

  /// The stream's head revision, 0 for an empty stream: the `expectedRevision` of the next append.
  func head(of stream: JournalStream) async throws -> UInt64
}

/// One stored event, addressed by its per-stream `revision` (1-based, contiguous).
public struct EventRecord: Sendable, Equatable {
  public let stream: JournalStream
  public let revision: UInt64
  public let commandID: UUID
  public let payload: Data

  public init(stream: JournalStream, revision: UInt64, commandID: UUID, payload: Data) {
    self.stream = stream
    self.revision = revision
    self.commandID = commandID
    self.payload = payload
  }
}

/// One append-only stream in a journal: `lineage` in an agent's journal, `ledger` in a project's
/// message folder. On disk a stream is the file `<name>.log`, so a name is 1–64 lowercase letters,
/// digits and `-`: it can never leave its folder.
public struct JournalStream: Hashable, Sendable, CustomStringConvertible {
  public static let maximumNameLength = 64

  /// An agent's generations, rotation phases and active-generation CAS (`journal/lineage.log`).
  public static let lineage = JournalStream(checked: "lineage")
  /// A project's message states (`messages/<project-key>/ledger.log`).
  public static let ledger = JournalStream(checked: "ledger")

  public let name: String

  public init?(_ name: String) {
    let isPlain = name.unicodeScalars.allSatisfy { scalar in
      ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "-"
    }
    guard !name.isEmpty, name.count <= Self.maximumNameLength, isPlain else { return nil }
    self.name = name
  }

  private init(checked name: String) {
    self.name = name
  }

  /// `<name>.log`.
  public var fileName: String { name + ".log" }

  public var description: String { name }
}

/// Bounds every conformer enforces alike.
public enum JournalLimits {
  /// The payload bytes one append may carry (a message body is at most 16 KB). On disk one append is
  /// one line; a bound keeps every line small enough to read whole.
  public static let maximumAppendBytes = 512 * 1024

  static func check(_ events: [Data]) throws {
    guard !events.isEmpty else { throw JournalError.emptyEvents }
    let bytes = events.reduce(0) { $0 + $1.count }
    guard bytes <= maximumAppendBytes else {
      throw JournalError.appendTooLarge(bytes: bytes, limit: maximumAppendBytes)
    }
  }
}
