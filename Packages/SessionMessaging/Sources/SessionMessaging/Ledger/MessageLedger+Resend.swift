import AgentStateCore
import Foundation

/// Why Send Again was refused. `description` is what Corc's bubble and the Messages sheet say.
public enum ResendRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  case unknownMessage
  /// Only a failed or expired message is sent again; a not-confirmed one has Retry.
  case wrongState(MessageState)
  /// Each failed or expired message is sent again once: this is the message that did it.
  case alreadyResent(as: UUID)
  /// The address book is for another project than this ledger.
  case wrongProject
  /// The recipient is not a live agent of the project now: its pane closed, or another agent took its place.
  case recipientGone(name: String)
  /// The kept text fails today's body rules (a newer build tightened them).
  case body(MessageBodyError)
  case recipientFull(name: String, limit: Int)
  /// It was typed before, and the search of the recipient's records found that attempt whole: it got there.
  case reachedAfterAll(name: String)
  /// It was typed before, and the recipient's records could not be searched (the reason), so nothing is typed
  /// again on a guess.
  case notChecked(String)

  public var description: String {
    switch self {
    case .unknownMessage: "There is no such message."
    case .wrongState: "Only a failed or expired message can be sent again."
    case .alreadyResent: "This message was already sent again."
    case .wrongProject: "I can't send messages between projects."
    case .recipientGone(let name): "Pane \"\(name)\" is gone. The message can't be sent there again."
    case .body(let error): error.description
    case .recipientFull(let name, let limit): "Pane \"\(name)\" already has \(limit) messages waiting. Try again later."
    case .reachedAfterAll(let name): "That message reached pane \"\(name)\" after all."
    case .notChecked(let reason): "Not sent again: \(reason) I send a message again only after a search."
    }
  }
}

extension MessageLedgerState {
  /// Why Send Again of message `id` would be refused now, or nil when it would be stored. The one check: the
  /// ledger's `resend` runs it in the same step as its write, and Corc's ask runs it to offer the button, so the
  /// two never differ. `liveAgents`: the project's live agents now (the address book's ids). Pure, so it can't
  /// search: a message typed before is searched for by `resend` at the click (`reachedAfterAll`, `notChecked`).
  ///
  /// Only a failed or expired message, once, to a recipient that is still a live agent, whose text passes
  /// today's body rules, while the recipient has room in its queue. Every rule of a delivery (holds, the
  /// breaker, the loop guard, a rotation, a Codex pane's first turn) is the delivery loop's: a message sent
  /// again waits for them like any other. The sender's sends for the hour are the agent's, not Chase's: they
  /// don't count here.
  public func resendRefusal(of id: UUID, liveAgents: Set<AgentID>, limits: MessageLimits = .standard) -> ResendRefusal? {
    guard let original = message(id) else { return .unknownMessage }
    guard original.state == .failed || original.state == .expired else { return .wrongState(original.state) }
    if let resent = original.resentAs { return .alreadyResent(as: resent) }
    let name = original.message.recipientName
    guard liveAgents.contains(original.recipient) else { return .recipientGone(name: name) }
    if case .failure(let error) = MessageBody.make(original.body.text, limits: limits) { return .body(error) }
    let waiting = messages(to: original.recipient).filter(\.state.isWaiting)
    guard waiting.count < limits.waitingPerRecipient else {
      return .recipientFull(name: name, limit: limits.waitingPerRecipient)
    }
    return nil
  }
}

extension MessageLedger {
  /// Send Again (Chase's, never an agent's): stores the failed or expired message `id` again, as a NEW waiting
  /// message to the same recipient — the same text, sender and hop, a wire id and a request id of its own, a
  /// fresh expiry, and `resentFrom` naming the original, which stays as it closed. Nothing is typed here: the
  /// delivery loop types it at the recipient's next pause, through every rule a message meets (it is one).
  /// Refused (`ResendRefusal`) by `resendRefusal(of:liveAgents:limits:)`, in the same step as the write, so a
  /// second click stores nothing (`alreadyResent`).
  ///
  /// A message may have been typed before it failed or expired (a Retry put it back in the queue after its search
  /// found nothing): a record that arrived while it waited again was not counted. So the recipient's records are
  /// searched first for EVERY attempt that may have written into the pane (`typedAttempts`, each with its own
  /// nonce and time; an attempt that wrote nothing is not one): found whole in any → refused (`reachedAfterAll`),
  /// nothing stored; else records that can't be searched → refused (`notChecked`); else (nothing, or the preface
  /// alone) → stored. A message never typed is not searched.
  public func resend(
    _ id: UUID, book: AgentAddressBook, search: any RecordedPromptSearching, now: Date
  ) async throws -> LedgerMessage {
    guard book.project == project else { throw ResendRefusal.wrongProject }
    let live = Set(book.agents.map(\.agentID))
    if let refusal = snapshot.resendRefusal(of: id, liveAgents: live, limits: limits) { throw refusal }
    if let original = snapshot.message(id) { try await searchTypedAttempts(of: original, search: search) }
    var resentID: UUID?
    let after = try await change(at: now) { state in
      if let refusal = state.resendRefusal(of: id, liveAgents: live, limits: self.limits) { throw refusal }
      guard let original = state.message(id), let recipient = book.agent(original.recipient) else {
        throw ResendRefusal.unknownMessage
      }
      let message = Self.resent(original, to: recipient, in: state, now: now, limits: self.limits)
      resentID = message.id
      return [.queued(message)]
    }
    guard let resentID, let message = after.message(resentID) else {
      throw LedgerError.unreadable(revision: after.revision, reason: "the message sent again is missing")
    }
    return message
  }

  /// Refuses Send Again when any attempt that may have written `original` into its pane is found whole in the
  /// recipient's records, or when one can't be searched.
  private func searchTypedAttempts(of original: LedgerMessage, search: any RecordedPromptSearching) async throws {
    var unchecked: String?
    for attempt in original.typedAttempts {
      let result = await search.search(
        for: attempt.markers(of: original.wireID), recordedBy: attempt.recipient, since: attempt.at)
      switch result {
      case .found: throw ResendRefusal.reachedAfterAll(name: original.message.recipientName)
      case .unavailable(let reason): unchecked = unchecked ?? reason
      case .prefaceOnly, .notFound: break
      }
    }
    if let unchecked { throw ResendRefusal.notChecked(unchecked) }
  }

  /// `original` as a new message: its own id, request id and wire id (never the original's), a fresh expiry,
  /// and the recipient's name now.
  private static func resent(
    _ original: LedgerMessage, to recipient: MessagingAgent, in state: MessageLedgerState, now: Date, limits: MessageLimits
  ) -> QueuedMessage {
    let id = UUID()
    let taken = state.openWireIDs(to: original.recipient).union([original.wireID])
    return QueuedMessage(
      id: id, wireID: MessageWireID.make(for: id, avoiding: taken), requestID: UUID(), sender: original.sender,
      senderName: original.message.senderName, recipient: original.recipient, recipientName: recipient.name,
      body: original.body, hop: original.hop, expiresAt: now.addingTimeInterval(limits.expiry), resentFrom: original.id)
  }
}
