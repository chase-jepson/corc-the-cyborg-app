import Foundation

/// Why a lineage could not be folded. `description` is the plain reason.
public enum LineageError: Error, Equatable, Sendable, CustomStringConvertible {
  /// An event in a format this build does not know (a newer Corc wrote it).
  case unsupportedVersion(revision: UInt64, version: Int)
  case unreadable(revision: UInt64, reason: String)
  /// An event that cannot follow the ones before it.
  case inconsistent(revision: UInt64, reason: String)
  /// Records handed to `folding` must start right after the lineage's revision.
  case outOfOrder(expected: UInt64, found: UInt64)

  public var description: String {
    switch self {
    case .unsupportedVersion(let revision, let version):
      "Entry \(revision) is in format \(version), which this version of Corc can't read."
    case .unreadable(let revision, let reason): "Entry \(revision) can't be read: \(reason)."
    case .inconsistent(let revision, let reason): "Entry \(revision) doesn't fit the history: \(reason)."
    case .outOfOrder(let expected, let found): "Expected entry \(expected), found \(found)."
    }
  }
}

extension AgentLineage {
  static let modelNameLimit = 200
  static let phaseNameLimit = 64
  static let reasonLimit = 1_000

  /// The lineage of `records`, the whole stream from revision 1.
  public static func fold(_ records: [EventRecord]) throws -> AgentLineage {
    try empty.folding(records)
  }

  /// This lineage plus `records`, which must start at `revision + 1`. A reader keeps up with a journal
  /// another process writes this way.
  public func folding(_ records: [EventRecord]) throws -> AgentLineage {
    try records.reduce(self) { lineage, record in
      guard record.revision == lineage.revision + 1 else {
        throw LineageError.outOfOrder(expected: lineage.revision + 1, found: record.revision)
      }
      return try lineage.applying(LineageEvent.decode(record.payload, revision: record.revision))
    }
  }

  /// This lineage with `event` as its next revision. Throws `inconsistent` for an event that cannot
  /// follow. `LineageStore` runs this check before it appends, so such an event is never written: a
  /// journal the fold refuses turns the agent's automation off until a person looks.
  public func applying(_ event: LineageEvent) throws -> AgentLineage {
    let revision = self.revision + 1
    guard event.version == LineageEvent.currentVersion else {
      throw LineageError.unsupportedVersion(revision: revision, version: event.version)
    }
    var next = self
    next.revision = revision
    do {
      switch event.change {
      case .generationStarted(let start): try next.start(start, at: event.at)
      case .processAttached(let generation, let process): try next.attach(process, to: generation)
      case .conversationBound(let generation, let conversation): try next.bind(conversation, to: generation)
      case .rotationPhase(let phase, let successor): try next.mark(phase: phase, successor: successor, at: event.at)
      case .cutoverWon(let from, let to, let conversation):
        try next.cutOver(from: from, to: to, conversation: conversation)
      case .rolledBack(let from, let successor, let reason):
        try next.rollBack(from: from, successor: successor, reason: reason)
      case .retired(let generation): try next.retire(generation, at: event.at)
      }
    } catch let refusal as Refusal {
      throw LineageError.inconsistent(revision: revision, reason: refusal.reason)
    }
    return next
  }

  // MARK: Rules — each runs on the copy `applying` returns

  private struct Refusal: Error {
    let reason: String
  }

  private mutating func start(_ start: GenerationStart, at: Date) throws {
    guard start.model.count <= Self.modelNameLimit, ArgumentText.isSafe(start.model, extra: ["[", "]"]) else {
      throw Refusal(reason: "the model name is not one a CLI takes")
    }
    if let highest = highestGeneration {
      guard start.generation == (try? highest.next()) else {
        throw Refusal(reason: "generation \(start.generation) does not follow \(highest)")
      }
    } else if start.reason.isSuccessor {
      throw Refusal(reason: "a first generation can't be a \(start.reason.rawValue)")
    }
    switch start.reason {
    case .launch:
      guard generations.isEmpty else { throw Refusal(reason: "only an agent's first generation is a launch") }
      begin(start, at: at, status: .active)
    case .relaunch:
      guard rotation == nil else { throw Refusal(reason: "a relaunch can't start during a rotation") }
      begin(start, at: at, status: .active)
    case .rotation, .failover:
      guard let active = activeGeneration else { throw Refusal(reason: "a successor needs an active generation") }
      guard rotation?.successor == nil else { throw Refusal(reason: "this rotation has a successor already") }
      rotation = RotationInFlight(
        predecessor: active, successor: start.generation, phase: rotation?.phase, since: rotation?.since ?? at)
      begin(start, at: at, status: .candidate)
    }
  }

  /// Adds the generation's record. An active start supersedes the active generation.
  private mutating func begin(_ start: GenerationStart, at: Date, status: GenerationStatus) {
    let predecessor = activeGeneration
    if status == .active, let predecessor {
      setStatus(.superseded, of: predecessor)
      activeGeneration = nil
    }
    generations.append(
      GenerationRecord(
        start: start, startedAt: at, predecessor: predecessor, status: status, conversation: start.conversation,
        process: nil, retiredAt: nil))
    if status == .active { activeGeneration = start.generation }
  }

  private mutating func attach(_ process: AgentProcessIdentity, to generation: Generation) throws {
    let index = try indexOfRunning(generation)
    guard generations[index].process == nil else { throw Refusal(reason: "generation \(generation) has a process already") }
    generations[index].process = process
  }

  private mutating func bind(_ conversation: ConversationID, to generation: Generation) throws {
    let index = try indexOfRunning(generation)
    guard generations[index].status == .active || generations[index].status == .candidate else {
      throw Refusal(reason: "generation \(generation) is no longer in use")
    }
    generations[index].conversation = conversation
  }

  private mutating func mark(phase: String, successor: Generation?, at: Date) throws {
    guard Self.isPlain(phase, limit: Self.phaseNameLimit) else {
      throw Refusal(reason: "the phase name is empty or too long")
    }
    guard let active = activeGeneration else { throw Refusal(reason: "no generation is active") }
    var current = rotation ?? RotationInFlight(predecessor: active, successor: nil, phase: nil, since: at)
    if let successor, current.successor != successor {
      throw Refusal(reason: "generation \(successor) is not this rotation's successor")
    }
    current.phase = phase
    rotation = current
  }

  private mutating func cutOver(from: Generation, to: Generation, conversation: ConversationID) throws {
    guard let current = rotation, let successor = current.successor else {
      throw Refusal(reason: "no rotation with a successor is under way")
    }
    guard from == current.predecessor, from == activeGeneration else {
      throw Refusal(reason: "generation \(from) is not the active generation")
    }
    guard to == successor else { throw Refusal(reason: "generation \(to) is not this rotation's successor") }
    setStatus(.superseded, of: from)
    setStatus(.active, of: to)
    if let index = generations.firstIndex(where: { $0.generation == to }) {
      generations[index].conversation = conversation
    }
    activeGeneration = to
    rotation = nil
  }

  private mutating func rollBack(from: Generation, successor: Generation?, reason: String) throws {
    guard Self.isPlain(reason, limit: Self.reasonLimit) else { throw Refusal(reason: "the reason is empty or too long") }
    guard let current = rotation else { throw Refusal(reason: "no rotation is under way") }
    guard from == current.predecessor else { throw Refusal(reason: "generation \(from) did not start this rotation") }
    guard successor == current.successor else { throw Refusal(reason: "the successor does not match this rotation") }
    if let successor { setStatus(.rolledBack, of: successor) }
    rotation = nil
  }

  private mutating func retire(_ generation: Generation, at: Date) throws {
    let index = try indexOfRunning(generation)
    switch generations[index].status {
    case .superseded, .rolledBack:
      generations[index].retiredAt = at
    case .active:
      throw Refusal(reason: "the active generation ends only when a cutover or a relaunch replaces it")
    case .candidate:
      throw Refusal(reason: "a successor ends only after its rotation rolls back")
    }
  }

  /// The index of a generation that started and has not ended.
  private func indexOfRunning(_ generation: Generation) throws -> Int {
    guard let index = generations.firstIndex(where: { $0.generation == generation }) else {
      throw Refusal(reason: "generation \(generation) never started")
    }
    guard !generations[index].isRetired else { throw Refusal(reason: "generation \(generation) has ended") }
    return index
  }

  private mutating func setStatus(_ status: GenerationStatus, of generation: Generation) {
    guard let index = generations.firstIndex(where: { $0.generation == generation }) else { return }
    generations[index].status = status
  }

  /// Not empty, at most `limit` characters, no line breaks or control characters.
  private static func isPlain(_ text: String, limit: Int) -> Bool {
    !text.isEmpty && text.count <= limit
      && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
  }
}
