import AgentStateCore
import Foundation

/// An agent's message turns (A13), folded from the ledger so they survive a restart.
public struct AgentTurns: Sendable, Equatable {
  /// Message-started turns since the owner last prompted it or clicked Keep Delivering.
  public internal(set) var streak: Int
  /// The hop of the message that started its current turn; 0 when the owner started it.
  public internal(set) var turnHop: Int
  /// When a message last started a turn here. An owner prompt recorded before it is an old one: it
  /// resets nothing.
  public internal(set) var lastReachAt: Date?

  public init(streak: Int, turnHop: Int, lastReachAt: Date? = nil) {
    self.streak = streak
    self.turnHop = turnHop
    self.lastReachAt = lastReachAt
  }

  public static let ownerTurn = AgentTurns(streak: 0, turnHop: 0)

  /// No message turn counts: the owner started the current turn.
  public var isOwnerTurn: Bool { streak == 0 && turnHop == 0 }
}

/// A project's messages, folded from its ledger stream. Every change goes through `applying`, which
/// refuses an illegal transition: `MessageLedger` checks a change here before it writes it, so a ledger
/// file holding one was written by something else, and the fold refuses it as a whole.
///
/// The fold runs in place — one copy of the state per change, not per event — and keeps per-recipient
/// indexes (the open wire ids, the message in flight), so loading a ledger grows with its size, not its
/// square.
public struct MessageLedgerState: Sendable, Equatable {
  public internal(set) var revision: UInt64 = 0
  private var byID: [UUID: LedgerMessage] = [:]
  private var order: [UUID] = []
  private var byRecipient: [AgentID: [UUID]] = [:]
  private var requests: [RequestKey: UUID] = [:]
  private var turnsByAgent: [AgentID: AgentTurns] = [:]
  private var openWire: [AgentID: Set<MessageWireID>] = [:]
  private var inFlight: [AgentID: UUID] = [:]
  private var floors: [AgentID: Generation] = [:]

  public static let empty = MessageLedgerState()

  private struct RequestKey: Hashable, Sendable {
    let sender: AgentID
    let request: UUID
  }

  // MARK: Reading

  /// Every message, oldest first.
  public var messages: [LedgerMessage] { order.compactMap { byID[$0] } }

  public func message(_ id: UUID) -> LedgerMessage? { byID[id] }

  /// The messages to `agent`, oldest first: its queue order.
  public func messages(to agent: AgentID) -> [LedgerMessage] {
    (byRecipient[agent] ?? []).compactMap { byID[$0] }
  }

  /// The message being typed into `agent`, if any: one at a time.
  public func inFlight(to agent: AgentID) -> LedgerMessage? {
    inFlight[agent].flatMap { byID[$0] }
  }

  /// The message `sender` already sent for `request`, if any.
  public func message(sentBy sender: AgentID, request: UUID) -> LedgerMessage? {
    requests[RequestKey(sender: sender, request: request)].flatMap { byID[$0] }
  }

  public func turns(of agent: AgentID) -> AgentTurns { turnsByAgent[agent] ?? .ownerTurn }

  /// The lowest generation of `agent` a message may still be typed into: its last won cutover's
  /// successor (A3); nil before any cutover.
  public func floor(of agent: AgentID) -> Generation? { floors[agent] }

  /// The wire ids `agent`'s open messages use: a new message to it must not reuse one.
  public func openWireIDs(to agent: AgentID) -> Set<MessageWireID> { openWire[agent] ?? [] }

  // MARK: Folding

  /// The state of `records`, the whole stream from revision 1.
  public static func fold(_ records: [EventRecord]) throws -> MessageLedgerState {
    try empty.folding(records)
  }

  /// This state plus `records`, which must start at `revision + 1`. A read-only ledger keeps up with a
  /// file another Corc writes this way.
  public func folding(_ records: [EventRecord]) throws -> MessageLedgerState {
    var next = self
    for record in records {
      guard record.revision == next.revision + 1 else {
        throw LedgerError.outOfOrder(expected: next.revision + 1, found: record.revision)
      }
      try next.apply(LedgerEvent.decode(record.payload, revision: record.revision))
    }
    return next
  }

  /// This state with `event` as its next revision, or `LedgerError.illegal` for a change that cannot
  /// follow.
  public func applying(_ event: LedgerEvent) throws -> MessageLedgerState {
    try applying([event])
  }

  /// This state with `events` as its next revisions, in order; refused as a whole if one can't follow.
  public func applying(_ events: [LedgerEvent]) throws -> MessageLedgerState {
    var next = self
    for event in events { try next.apply(event) }
    return next
  }

  /// Applies one event in place. A refusal leaves this copy half-changed: callers drop it.
  private mutating func apply(_ event: LedgerEvent) throws {
    let revision = self.revision + 1
    guard event.version == LedgerEvent.currentVersion else {
      throw LedgerError.unsupportedVersion(revision: revision, version: event.version)
    }
    do {
      try apply(event.change, at: event.at)
    } catch let refusal as Refusal {
      throw LedgerError.illegal(revision: revision, reason: refusal.reason)
    }
    self.revision = revision
  }

  // MARK: Rules

  private struct Refusal: Error {
    let reason: String
  }

  private mutating func apply(_ change: LedgerChange, at: Date) throws {
    switch change {
    case .queued(let message): try queue(message, at: at)
    case .typing(let id, let into, let bodyNonce): try startTyping(id, into: into, bodyNonce: bodyNonce, at: at)
    case .returned(let id, _): try returnToQueue(id, at: at)
    case .delivered(let id, let evidence): try deliver(id, evidence: evidence, at: at)
    case .uncertain(let id, let reason, let why): try markUncertain(id, reason: reason, why: why, at: at)
    case .acknowledged(let id, let by): try acknowledge(id, by: by, at: at)
    case .bodyRead(let id, let by): try bodyRead(id, by: by, at: at)
    case .requeued(let id): try move(id, from: [.uncertain], to: .queued, at: at) { $0.uncertainReason = nil }
    case .failed(let id, let reason): try move(id, from: [.queued], to: .failed, at: at) { $0.failureReason = reason }
    case .expired(let id): try move(id, from: [.queued], to: .expired, at: at)
    case .cancelled(let id): try move(id, from: [.queued, .uncertain], to: .cancelled, at: at)
    case .ownerPrompted(let agent):
      turnsByAgent[agent] = AgentTurns(streak: 0, turnHop: 0, lastReachAt: turns(of: agent).lastReachAt)
    case .keepDelivering(let agent):
      let turns = turns(of: agent)
      turnsByAgent[agent] = AgentTurns(streak: 0, turnHop: turns.turnHop, lastReachAt: turns.lastReachAt)
    case .generationFloor(let agent, let generation):
      floors[agent] = max(floors[agent] ?? generation, generation)
    }
  }

  private mutating func queue(_ message: QueuedMessage, at: Date) throws {
    guard byID[message.id] == nil else { throw Refusal(reason: "message \(message.id) is already in the ledger") }
    let key = RequestKey(sender: message.sender.agentID, request: message.requestID)
    guard requests[key] == nil else { throw Refusal(reason: "request \(message.requestID) was already sent") }
    guard message.sender.agentID != message.recipient else { throw Refusal(reason: "a message to its own sender") }
    guard message.hop >= 1 else { throw Refusal(reason: "hop \(message.hop) is below 1") }
    guard !openWireIDs(to: message.recipient).contains(message.wireID) else {
      throw Refusal(reason: "wire id \(message.wireID) is already open for this recipient")
    }
    if let original = message.resentFrom { try checkResend(message, of: original) }
    byID[message.id] = LedgerMessage(message: message, createdAt: at)
    order.append(message.id)
    byRecipient[message.recipient, default: []].append(message.id)
    requests[key] = message.id
    openWire[message.recipient, default: []].insert(message.wireID)
    if let original = message.resentFrom { byID[original]?.resentAs = message.id }
  }

  /// Send Again: the same text from the same sender to the same recipient, at the same hop, under a wire id of
  /// its own, for a failed or expired message that was not sent again before. The original stays as it closed.
  private func checkResend(_ message: QueuedMessage, of id: UUID) throws {
    guard let original = byID[id] else { throw Refusal(reason: "message \(message.wireID) sends again a message that isn't here") }
    guard original.state == .failed || original.state == .expired else {
      throw Refusal(reason: "message \(original.wireID) is \(original.state.rawValue), so it can't be sent again")
    }
    guard original.resentAs == nil else { throw Refusal(reason: "message \(original.wireID) was already sent again") }
    guard original.recipient == message.recipient, original.sender == message.sender, original.body == message.body,
      original.hop == message.hop, original.wireID != message.wireID
    else { throw Refusal(reason: "message \(message.wireID) is not message \(original.wireID) sent again") }
  }

  /// One message in flight per recipient, into the recipient agent only.
  private mutating func startTyping(_ id: UUID, into: AgentRef, bodyNonce: BodyNonce, at: Date) throws {
    let current = try existing(id)
    guard into.agentID == current.recipient else { throw Refusal(reason: "typing into an agent it isn't for") }
    if let busy = inFlight[current.recipient], busy != id {
      throw Refusal(reason: "another message to this recipient is being typed")
    }
    try move(id, from: [.queued], to: .typing, at: at) { message in
      message.attempts += 1
      message.lastAttempt = DeliveryAttemptRecord(recipient: into, bodyNonce: bodyNonce, at: at)
    }
  }

  /// Nothing reached the pane: waiting again. From not confirmed too when a cutover marked the attempt
  /// `rotated` before the injector said it wrote nothing.
  private mutating func returnToQueue(_ id: UUID, at: Date) throws {
    let current = try existing(id)
    let allowed: Set<MessageState> = current.uncertainReason == .rotated ? [.typing, .uncertain] : [.typing]
    try move(id, from: allowed, to: .queued, at: at) { message in
      message.uncertainReason = nil
      // A rotated attempt the injector then said it never wrote: no bytes after all.
      if current.state == .uncertain, message.typedAttempts.last == message.lastAttempt { message.typedAttempts.removeLast() }
    }
  }

  private mutating func deliver(_ id: UUID, evidence: DeliveryEvidence, at: Date) throws {
    let firstReach = try existing(id).isFirstReach
    try move(id, from: [.typing, .uncertain], to: .delivered, at: at) { message in
      message.deliveredAt = at
      message.evidence = evidence
      message.uncertainReason = nil
    }
    if firstReach { reached(try existing(id), at: at) }
  }

  /// Not confirmed, from being typed. A body found lost — the recipient recorded the preface alone — also
  /// replaces another not-confirmed reason, and counts the turn the preface started.
  private mutating func markUncertain(_ id: UUID, reason: UncertainReason, why: WithheldEnter?, at: Date) throws {
    let current = try existing(id)
    let isLateBodyLoss = reason == .bodyLost && current.uncertainReason != .bodyLost
    let allowed: Set<MessageState> = isLateBodyLoss ? [.typing, .uncertain] : [.typing]
    try move(id, from: allowed, to: .uncertain, at: at) { message in
      // The reason's observer drops `why` for every reason but a held-back Enter.
      message.withheldEnter = why
      message.uncertainReason = reason
    }
    if reason == .bodyLost, current.isFirstReach { reached(try existing(id), at: at) }
  }

  /// Only the recipient agent acknowledges, from any of its generations: a successor confirms what its
  /// predecessor got. An acknowledgement before the record arrived is a delivery too. A message whose body
  /// was lost can't be acknowledged until the recipient fetched its text (`bodyRead`).
  private mutating func acknowledge(_ id: UUID, by: AgentRef, at: Date) throws {
    let current = try existing(id)
    guard by.agentID == current.recipient else { throw Refusal(reason: "only the recipient acknowledges a message") }
    guard current.uncertainReason != .bodyLost else {
      throw Refusal(reason: "the body of message \(current.wireID) never arrived")
    }
    let firstReach = current.isFirstReach
    try move(id, from: [.typing, .delivered, .uncertain], to: .acknowledged, at: at) { message in
      message.acknowledgedAt = at
      message.uncertainReason = nil
      if message.deliveredAt == nil { message.deliveredAt = at }
    }
    if firstReach { reached(try existing(id), at: at) }
  }

  /// The recipient fetched a not-confirmed message's text with `read_messages`: delivered. Reading starts
  /// no turn of its own.
  private mutating func bodyRead(_ id: UUID, by: AgentRef, at: Date) throws {
    let current = try existing(id)
    guard by.agentID == current.recipient else { throw Refusal(reason: "only the recipient reads a message") }
    try move(id, from: [.uncertain], to: .delivered, at: at) { message in
      message.deliveredAt = at
      message.evidence = .readMessages
      message.uncertainReason = nil
    }
  }

  /// A message started a turn in its recipient: one more message turn in a row, the turn's hop, and when.
  /// Once per message: a lost body already counted when its preface was recorded.
  private mutating func reached(_ message: LedgerMessage, at: Date) {
    let turns = turns(of: message.recipient)
    turnsByAgent[message.recipient] = AgentTurns(streak: turns.streak + 1, turnHop: message.hop, lastReachAt: at)
  }

  private mutating func move(
    _ id: UUID, from allowed: Set<MessageState>, to state: MessageState, at: Date,
    _ update: (inout LedgerMessage) -> Void = { _ in }
  ) throws {
    guard var message = byID[id] else { throw Refusal(reason: "no message \(id)") }
    guard allowed.contains(message.state) else {
      throw Refusal(reason: "message \(message.wireID) can't go from \(message.state.rawValue) to \(state.rawValue)")
    }
    let previous = message.state
    message.state = state
    message.updatedAt = at
    update(&message)
    // An attempt that left `typing` any way but back to the queue may have written into the pane.
    if previous == .typing, state != .queued, let attempt = message.lastAttempt { message.typedAttempts.append(attempt) }
    byID[id] = message
    if previous.isOpen, !state.isOpen { openWire[message.recipient]?.remove(message.wireID) }
    if previous == .typing { inFlight[message.recipient] = nil }
    if state == .typing { inFlight[message.recipient] = id }
  }

  private func existing(_ id: UUID) throws -> LedgerMessage {
    guard let message = byID[id] else { throw Refusal(reason: "no message \(id)") }
    return message
  }
}

extension LedgerMessage {
  /// Reaching the recipient now would be its first time: it is being typed, or not confirmed for a
  /// reason other than a recorded preface.
  fileprivate var isFirstReach: Bool {
    state == .typing || (state == .uncertain && uncertainReason != .bodyLost)
  }
}
