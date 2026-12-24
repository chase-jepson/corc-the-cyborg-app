import AgentStateCore
import Foundation

extension MessageLedger {
  public func state(of id: UUID) -> LedgerMessage? { snapshot.message(id) }

  /// What `agent` got and has not acknowledged — delivered or not confirmed, from any of its
  /// generations — in queue order, a page at a time so one response stays under the bridge's size cap.
  /// `after` is the `next` of the page before; `limit` (default `readPage`) is held to
  /// 1…`maximumReadPage`. A cursor that names no message to `agent` is refused (`ReadRefusal`). Changes
  /// nothing: the Messages list and the kickoff read this; the agent's own `read_messages` is
  /// `readMessages`.
  public func unconfirmed(for agent: AgentID, after cursor: MessageCursor? = nil, limit: Int? = nil) throws -> MessagePage {
    try Self.page(of: snapshot, for: agent, after: cursor, limit: limit, limits: limits)
  }

  /// `read_messages` from the recipient itself (any of its generations): a page of `unconfirmed`, `after`
  /// as the agent sent it. A cursor that isn't one of this agent's (or isn't a cursor) is refused. A
  /// not-confirmed message on the page has its text with the agent now, so it turns delivered
  /// (`readMessages`) and the agent can acknowledge it — the way out for a message whose body was lost.
  public func readMessages(
    for reader: AgentRef, after cursorText: String? = nil, limit: Int? = nil, now: Date
  ) async throws -> MessagePage {
    var cursor: MessageCursor?
    if let cursorText {
      guard let parsed = MessageCursor(cursorText) else { throw ReadRefusal.unknownCursor }
      cursor = parsed
    }
    var page = MessagePage(messages: [], next: nil)
    let after = try await change(at: now) { state in
      page = try Self.page(of: state, for: reader.agentID, after: cursor, limit: limit, limits: limits)
      return page.messages.filter { $0.state == .uncertain }.map { .bodyRead($0.id, by: reader) }
    }
    return MessagePage(messages: page.messages.compactMap { after.message($0.id) }, next: page.next)
  }

  /// `read_messages` as the bridge serves it (review-f2 B1, N2): the reader's NEWEST `limit` (default
  /// `readPage`) unconfirmed messages, in queue order, picked and read in ONE step, so a delivery that
  /// lands meanwhile never pushes the newest one off the page. `changingState` (the agent's active, shown
  /// generation): a not-confirmed message on the page turns delivered, as in `readMessages`; without it
  /// nothing changes.
  public func readNewest(
    for reader: AgentRef, limit: Int? = nil, changingState: Bool, now: Date
  ) async throws -> [LedgerMessage] {
    guard changingState else { return Self.newest(of: snapshot, for: reader.agentID, limit: limit, limits: limits) }
    var page: [LedgerMessage] = []
    let after = try await change(at: now) { state in
      page = Self.newest(of: state, for: reader.agentID, limit: limit, limits: limits)
      return page.filter { $0.state == .uncertain }.map { .bodyRead($0.id, by: reader) }
    }
    return page.compactMap { after.message($0.id) }
  }

  /// `message_status`. `id` is a request id (a UUID) or a wire id:
  /// - a request id names one of `asker`'s OWN sends — a sender whose send timed out holds only that id;
  ///   another agent's request id is never found;
  /// - otherwise the first 16–24 hex run in `id` is a wire id: the newest message with it that `asker`
  ///   sent or got.
  public func status(of id: String, askedBy asker: AgentRef) throws -> LedgerMessage {
    let trimmed = id.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`").union(.whitespacesAndNewlines))
    if let request = UUID(uuidString: trimmed) { return try status(ofRequest: request, askedBy: asker) }
    guard let wireID = MessageWireID.first(in: trimmed) else { throw StatusRefusal.noMessage(id) }
    let message = snapshot.messages.last { message in
      message.wireID == wireID && (message.sender.agentID == asker.agentID || message.recipient == asker.agentID)
    }
    guard let message else { throw StatusRefusal.noMessage(id) }
    return message
  }

  /// `message_status` with `send_request_id`: one of `asker`'s OWN sends, by the request id it sent with
  /// — what a sender whose send timed out holds. Another agent's request id is never found.
  public func status(ofRequest request: UUID, askedBy asker: AgentRef) throws -> LedgerMessage {
    guard let message = snapshot.message(sentBy: asker.agentID, request: request) else { throw StatusRefusal.noRequest }
    return message
  }

  private static func page(
    of state: MessageLedgerState, for agent: AgentID, after cursor: MessageCursor?, limit: Int?, limits: MessageLimits
  ) throws -> MessagePage {
    let messages = state.messages(to: agent)
    var start = messages.startIndex
    if let cursor {
      guard let index = messages.firstIndex(where: { $0.id == cursor.messageID }) else { throw ReadRefusal.unknownCursor }
      start = messages.index(after: index)
    }
    let size = pageSize(limit, limits)
    let unconfirmed = messages[start...].filter(isUnconfirmed)
    let page = Array(unconfirmed.prefix(size))
    let next = unconfirmed.count > size ? page.last.map { MessageCursor(after: $0.id) } : nil
    return MessagePage(messages: page, next: next)
  }

  private static func newest(
    of state: MessageLedgerState, for agent: AgentID, limit: Int?, limits: MessageLimits
  ) -> [LedgerMessage] {
    Array(state.messages(to: agent).filter(isUnconfirmed).suffix(pageSize(limit, limits)))
  }

  /// `limit` held to 1…`maximumReadPage`, `readPage` when not given.
  private static func pageSize(_ limit: Int?, _ limits: MessageLimits) -> Int {
    min(max(limit ?? limits.readPage, 1), limits.maximumReadPage)
  }

  /// Delivered or not confirmed, and not acknowledged.
  private static func isUnconfirmed(_ message: LedgerMessage) -> Bool {
    message.state == .delivered || message.state == .uncertain
  }
}
