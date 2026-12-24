import AgentStateCore
import Foundation

extension MessageLedger {
  static let detailCharacters = 200

  // MARK: Typing

  /// The write-ahead record, before the first byte of `attempt` goes to the pane. Refused when the
  /// attempt's generation is not `activeGeneration` or is below the agent's cutover floor (the planner
  /// stamps again), the message is not waiting or has expired, or another message to the recipient is
  /// in flight.
  public func beginTyping(_ attempt: MessageAttempt, activeGeneration: Generation?, now: Date) async throws {
    try await change(at: now) { state in
      guard activeGeneration == attempt.recipient.generation else {
        throw DeliveryRefusal.staleGeneration(stamped: attempt.recipient.generation, active: activeGeneration)
      }
      // A generation below the agent's last won cutover never gets a message, whatever a pane still
      // shows until adopt (I3, A3).
      if let floor = state.floor(of: attempt.recipient.agentID), attempt.recipient.generation < floor {
        throw DeliveryRefusal.staleGeneration(stamped: attempt.recipient.generation, active: floor)
      }
      guard let message = state.message(attempt.messageID) else { throw DeliveryRefusal.unknownMessage }
      guard message.state == .queued else { throw DeliveryRefusal.wrongState(message.state) }
      guard message.message.expiresAt > now else { throw DeliveryRefusal.expired }
      guard state.inFlight(to: message.recipient) == nil else { throw DeliveryRefusal.recipientBusy }
      return [.typing(attempt.messageID, into: attempt.recipient, bodyNonce: attempt.bodyNonce)]
    }
  }

  /// Records what the injector returned for this very attempt (same generation and nonce). `submitted`
  /// changes nothing: the recipient's record decides. `enterWithheld` makes it not confirmed and keeps the
  /// injector's reason — its code and sentence — in the event (lane-paste R3). `notWritten` puts the
  /// message back in the queue — also when a cutover already marked the attempt `rotated`, so it goes to
  /// the successor.
  public func finishTyping(_ attempt: MessageAttempt, result: InjectionResult, now: Date) async throws {
    try await change(at: now) { state in
      guard let message = Self.current(attempt, in: state) else { return [] }
      switch result {
      case .submitted:
        return []
      case .enterWithheld(let detail, let code, let look):
        let why = WithheldEnter(code: code, detail: detail, look: look)
        return message.state == .typing ? [.uncertain(attempt.messageID, .enterWithheld, why: why)] : []
      case .notWritten(let detail):
        let isUnwritten = message.state == .typing || message.uncertainReason == .rotated
        return isUnwritten ? [.returned(attempt.messageID, detail: Self.oneLine(detail))] : []
      }
    }
  }

  /// The injector threw: it may have written part of the message, so it is not confirmed
  /// (`interrupted`) and never typed again before a search.
  public func typingInterrupted(_ attempt: MessageAttempt, now: Date) async throws {
    try await change(at: now) { state in
      Self.current(attempt, in: state)?.state == .typing ? [.uncertain(attempt.messageID, .interrupted)] : []
    }
  }

  /// The confirmation window closed with no record (§3.4 breaker): not confirmed. A message no longer
  /// being typed is left alone.
  public func markUnconfirmed(_ id: UUID, now: Date) async throws {
    try await change(at: now) { state in
      state.message(id)?.state == .typing ? [.uncertain(id, .notRecorded)] : []
    }
  }

  // MARK: Evidence

  /// A prompt the recipient recorded. It answers a message being typed into, or not confirmed in, that
  /// very generation before the record, whose wire id it holds. With that attempt's body nonce too, the
  /// message is delivered (returned). With the preface alone, the body never arrived: the message is not
  /// confirmed (`bodyLost`), never delivered, and its turn counts. A prompt that holds none of the
  /// recipient's message ids starts the loop guard over only when it is the owner's (`.owner`) and newer
  /// than the last message turn (A13).
  @discardableResult
  public func record(_ prompt: RecordedPrompt) async throws -> [LedgerMessage] {
    let agent = prompt.recipient.agentID
    var delivered: [UUID] = []
    let after = try await change(at: prompt.recordedAt) { state in
      let ids = prompt.wireIDs
      let named = state.messages(to: agent).filter { ids.contains($0.wireID) && $0.lastAttempt?.recipient == prompt.recipient }
      let answered = named.compactMap { message -> (message: LedgerMessage, nonce: BodyNonce)? in
        guard message.state == .typing || message.state == .uncertain, let attempt = message.lastAttempt,
          prompt.recordedAt.epochMilliseconds >= attempt.at.epochMilliseconds
        else { return nil }
        return (message, attempt.bodyNonce)
      }
      delivered = answered.filter { prompt.holdsBody($0.nonce) }.map(\.message.id)
      let bodyLost = answered.filter { !prompt.holdsBody($0.nonce) && $0.message.uncertainReason != .bodyLost }
        .map(\.message.id)
      let isOwner = named.isEmpty && Self.resetsTurns(prompt, state.turns(of: agent))
      return delivered.map { .delivered($0, .promptRecord) } + bodyLost.map { .uncertain($0, .bodyLost) }
        + (isOwner ? [.ownerPrompted(agent)] : [])
    }
    return delivered.compactMap { after.message($0) }
  }

  /// `ack_message` from `agent`: confirms the message to it with this wire id — the first 16–24 hex run in
  /// `wire`, so a copied trailing period does no harm. Acknowledging one already confirmed returns it
  /// unchanged. One whose body never arrived is refused until `read_messages` fetched its text.
  public func acknowledge(_ wire: String, by agent: AgentRef, now: Date) async throws -> LedgerMessage {
    guard let wireID = MessageWireID.first(in: wire) else { throw AcknowledgementRefusal.notFound(wire) }
    var confirmed: UUID?
    let after = try await change(at: now) { state in
      let named = state.messages(to: agent.agentID).filter { $0.wireID == wireID }
      if let open = named.last(where: { [.typing, .delivered, .uncertain].contains($0.state) }) {
        guard open.uncertainReason != .bodyLost else { throw AcknowledgementRefusal.bodyNotArrived }
        confirmed = open.id
        return [.acknowledged(open.id, by: agent)]
      }
      guard let done = named.last(where: { $0.state == .acknowledged }) else { throw AcknowledgementRefusal.notFound(wire) }
      confirmed = done.id
      return []
    }
    guard let confirmed, let message = after.message(confirmed) else { throw AcknowledgementRefusal.notFound(wire) }
    return message
  }

  // MARK: Helpers

  /// The message when its last attempt is `attempt` (same generation and nonce).
  static func current(_ attempt: MessageAttempt, in state: MessageLedgerState) -> LedgerMessage? {
    guard let message = state.message(attempt.messageID), let last = message.lastAttempt,
      last.recipient == attempt.recipient, last.bodyNonce == attempt.bodyNonce
    else { return nil }
    return message
  }

  /// The owner's own prompt, newer than the last message turn, after message turns: the loop guard starts
  /// over. A rotation write or a prompt of unknown origin never resets it.
  private static func resetsTurns(_ prompt: RecordedPrompt, _ turns: AgentTurns) -> Bool {
    guard prompt.origin == .owner, !turns.isOwnerTurn else { return false }
    guard let lastReach = turns.lastReachAt else { return true }
    return prompt.recordedAt.epochMilliseconds > lastReach.epochMilliseconds
  }

  /// A detail kept on one short, clean line.
  static func oneLine(_ text: String) -> String {
    let words = MessageBody.clean(text).split(whereSeparator: \.isWhitespace)
    return String(words.joined(separator: " ").prefix(detailCharacters))
  }
}
