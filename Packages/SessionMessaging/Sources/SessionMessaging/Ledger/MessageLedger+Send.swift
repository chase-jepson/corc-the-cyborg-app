import AgentStateCore
import Foundation

/// One `send_message` call, as the bridge hands it over.
public struct SendRequest: Sendable, Equatable {
  /// The tool call's id: a call the helper sends again (a timeout, a reconnect) is the same message.
  public let requestID: UUID
  /// Who sent it — from the socket peer's process tree, never from what the agent claims (A12).
  public let sender: AgentRef
  /// A name, a former name or an agent id (`AgentAddressBook`).
  public let to: String
  public let body: String

  public init(requestID: UUID, sender: AgentRef, to: String, body: String) {
    self.requestID = requestID
    self.sender = sender
    self.to = to
    self.body = body
  }

  /// A send whose request id came over the bridge as text (the helper's per-call client request id):
  /// nil unless it is a UUID. The helper makes one for each tool call and reuses it only when it sends
  /// that same call again. An id that starts over with the helper (a JSON-RPC id) would make a new send
  /// look like an old one, and the ledger would return the old message instead of storing the new one.
  public init?(clientRequestID: String, sender: AgentRef, to: String, body: String) {
    guard let requestID = UUID(uuidString: clientRequestID) else { return nil }
    self.init(requestID: requestID, sender: sender, to: to, body: body)
  }
}

/// Why a send was refused. `description` is what the sending agent's tool call returns.
public enum SendRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  /// The address book is for another project than this ledger.
  case wrongProject
  /// The sender isn't an agent of this project that Corc runs.
  case unknownSender
  /// The sender's generation is not the agent's active one (I3).
  case staleSender(sent: Generation, active: Generation)
  case address(AddressRefusal)
  case toSelf
  case body(MessageBodyError)
  /// The reply chain would pass the hop cap (A13).
  case chainTooLong(hop: Int, limit: Int)
  case tooManySends(limit: Int)
  case recipientFull(name: String, limit: Int)
  /// The sender already used this request id for a message with another recipient or text: not a resend
  /// of it, and nothing is stored (as the journal refuses a reused command id).
  case requestReused

  public var description: String {
    switch self {
    case .wrongProject: "Corc can't send messages between projects."
    case .unknownSender: "Corc doesn't run this agent in this project, so it can't send from it."
    case .staleSender(let sent, let active):
      sent > active
        ? "This session hasn't taken over from the one before it yet, so it can't send messages."
        : "This session has been replaced by a newer one, so it can't send messages."
    case .address(let refusal): refusal.description
    case .toSelf: "You can't send a message to yourself."
    case .body(let error): error.description
    case .chainTooLong: "Reply chain too long — ask your owner."
    case .tooManySends(let limit): "You sent \(limit) messages in the last hour. Try again later."
    case .recipientFull(let name, let limit): "\(name) already has \(limit) messages waiting. Try again later."
    case .requestReused: "This request id was already used for another message."
    }
  }
}

extension MessageLedger {
  /// Stores a message for delivery and returns it. Nothing is typed here: the delivery loop types it at
  /// the recipient's next pause. The same `requestID` from the same sender, for the same recipient and
  /// text, returns the first message and stores nothing new — found in the ledger's state, never by
  /// reusing a journal command id. The same id for another recipient or text is refused
  /// (`requestReused`). The request id is the sender's own key: another sender's equal id is another
  /// message.
  ///
  /// Refused (`SendRefusal`) when the sender is not this project's live agent at its active generation,
  /// the address names no single agent, the agent sends to itself, the body is empty or too long, the
  /// reply chain passes the hop cap, the sender used its sends for the hour, or the recipient has too
  /// many waiting.
  public func send(_ request: SendRequest, book: AgentAddressBook, now: Date) async throws -> LedgerMessage {
    let after = try await change(at: now) { state in
      if let first = state.message(sentBy: request.sender.agentID, request: request.requestID) {
        guard Self.isResend(request, of: first, book: book, limits: self.limits) else { throw SendRefusal.requestReused }
        return []
      }
      return [.queued(try self.checkedMessage(request, book: book, state: state, now: now))]
    }
    guard let message = after.message(sentBy: request.sender.agentID, request: request.requestID) else {
      throw LedgerError.unreadable(revision: after.revision, reason: "the sent message is missing")
    }
    return message
  }

  /// The request names the first message's recipient and, cleaned, its text.
  private static func isResend(
    _ request: SendRequest, of first: LedgerMessage, book: AgentAddressBook, limits: MessageLimits
  ) -> Bool {
    guard case .success(let recipient) = book.resolve(request.to), recipient.agentID == first.recipient,
      case .success(let body) = MessageBody.make(request.body, limits: limits)
    else { return false }
    return body == first.body
  }

  private nonisolated func checkedMessage(
    _ request: SendRequest, book: AgentAddressBook, state: MessageLedgerState, now: Date
  ) throws -> QueuedMessage {
    guard book.project == project else { throw SendRefusal.wrongProject }
    guard let sender = book.agent(request.sender.agentID) else { throw SendRefusal.unknownSender }
    guard sender.ref.generation == request.sender.generation else {
      throw SendRefusal.staleSender(sent: request.sender.generation, active: sender.ref.generation)
    }
    let recipient: MessagingAgent
    switch book.resolve(request.to) {
    case .success(let agent): recipient = agent
    case .failure(let refusal): throw SendRefusal.address(refusal)
    }
    guard recipient.agentID != sender.agentID else { throw SendRefusal.toSelf }
    let body: MessageBody
    switch MessageBody.make(request.body, limits: limits) {
    case .success(let made): body = made
    case .failure(let error): throw SendRefusal.body(error)
    }
    let hop = state.turns(of: sender.agentID).turnHop + 1
    guard hop <= limits.maximumHop else { throw SendRefusal.chainTooLong(hop: hop, limit: limits.maximumHop) }
    let windowStart = now.addingTimeInterval(-limits.sendWindow)
    // Send Again is Chase's, not the agent's: it neither uses nor counts the agent's sends.
    let recentSends = state.messages.filter {
      $0.sender.agentID == sender.agentID && $0.createdAt > windowStart && $0.message.resentFrom == nil
    }
    guard recentSends.count < limits.sendsPerWindow else { throw SendRefusal.tooManySends(limit: limits.sendsPerWindow) }
    let waiting = state.messages(to: recipient.agentID).filter(\.state.isWaiting)
    guard waiting.count < limits.waitingPerRecipient else {
      throw SendRefusal.recipientFull(name: recipient.name, limit: limits.waitingPerRecipient)
    }
    let id = UUID()
    return QueuedMessage(
      id: id, wireID: MessageWireID.make(for: id, avoiding: state.openWireIDs(to: recipient.agentID)),
      requestID: request.requestID, sender: request.sender, senderName: sender.name,
      recipient: recipient.agentID, recipientName: recipient.name, body: body, hop: hop,
      expiresAt: now.addingTimeInterval(limits.expiry))
  }
}
