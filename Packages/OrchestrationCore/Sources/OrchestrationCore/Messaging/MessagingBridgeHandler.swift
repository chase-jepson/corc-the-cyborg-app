import AgentBridgeCore
import AgentStateCore
import Foundation
import SessionMessaging

/// What the bridge handler needs from the App (core-three F2 #1): the caller's project, and a nudge to
/// the recipient's delivery loop after a send.
public protocol MessagingCallDirectory: Sendable {
  /// What `caller`'s project offers it now. Called before the ledger's request-id dedupe, so it may run
  /// twice at once for one tool call (the helper's resend): it must not change state beyond opening the
  /// project's one ledger.
  func project(of caller: AgentRef) async -> MessagingProjectAccess
  /// `message` was stored (or a resend found it stored): its recipient's loop looks now.
  func stored(_ message: LedgerMessage) async
}

public enum MessagingProjectAccess: Sendable {
  case open(MessagingProject)
  /// Messages are off for the caller: the setting, a second Corc, a ledger that can't be used.
  case off(String)
  /// Corc runs no agent pane for the caller (the bridge proved the process, but its pane is gone).
  case unknownCaller
}

/// The caller's project as the tools see it.
public struct MessagingProject: Sendable {
  public let ledger: MessageLedger
  /// The project's live agents, each at its active generation (I3).
  public let book: AgentAddressBook
  /// Each agent's state in plain words, for `list_sessions` ("working", "at its prompt").
  public let statuses: [AgentID: String]
  /// Why each recipient's next message waits, for `message_status`.
  public let holds: [AgentID: DeliveryHold]

  public init(
    ledger: MessageLedger, book: AgentAddressBook, statuses: [AgentID: String] = [:], holds: [AgentID: DeliveryHold] = [:]
  ) {
    self.ledger = ledger
    self.book = book
    self.statuses = statuses
    self.holds = holds
  }
}

/// The bridge's five tools over the message ledger (plan §3.9, S5 "For F2"). The caller is the one the
/// bridge PROVED from the socket peer (A12); the ledger checks the rest — same project, active generation
/// (I3), the loop guard (A13), the limits (PF15) — and dedupes a resent call by (caller, request id).
/// Nothing here changes state before the ledger does, so a resend arriving mid-call is safe.
public struct MessagingBridgeHandler: BridgeRequestHandling {
  public let directory: any MessagingCallDirectory
  public let now: @Sendable () -> Date

  public init(directory: any MessagingCallDirectory, now: @escaping @Sendable () -> Date = Date.init) {
    self.directory = directory
    self.now = now
  }

  public func handle(_ call: BridgeCall) async -> Result<BridgeResult, BridgeRefusal> {
    let project: MessagingProject
    switch await directory.project(of: call.caller) {
    case .open(let open): project = open
    case .off(let reason): return .failure(BridgeRefusal(.messagesOff, reason))
    case .unknownCaller: return .failure(.unknownCaller)
    }
    do {
      return .success(try await answer(call, in: project))
    } catch {
      return .failure(Self.refusal(for: error))
    }
  }

  private func answer(_ call: BridgeCall, in project: MessagingProject) async throws -> BridgeResult {
    let ledger = project.ledger
    let caller = call.caller
    switch call.operation {
    case .listSessions:
      let others = project.book.agents.filter { $0.agentID != caller.agentID }.map { agent in
        SessionEntry(
          name: agent.name, agentID: agent.agentID.description, provider: agent.provider.rawValue,
          status: project.statuses[agent.agentID] ?? "unknown", formerNames: agent.formerNames)
      }
      return .sessions(caller: project.book.agent(caller.agentID)?.name ?? "", others: others)
    case .sendMessage(let to, let body):
      let request = SendRequest(requestID: call.requestID, sender: caller, to: to, body: body)
      let message = try await ledger.send(request, book: project.book, now: now())
      await directory.stored(message)
      return .sent(Self.receipt(message, for: caller, in: project))
    case .readMessages:
      // The newest page, newest first (review-f2 B1: the tool takes no cursor, so the oldest unacknowledged
      // ones must not pin the page; acknowledging brings older ones up), in one ledger read (N2). Only the
      // agent's ACTIVE, shown generation's read changes state — a not-confirmed message it fetched turns
      // delivered (B2). A staged successor or a retiring predecessor reads without a side effect: after a
      // rollback its process is gone, and the text with it.
      let isActive = project.book.agent(caller.agentID)?.ref == caller
      let newest = try await ledger.readNewest(for: caller, changingState: isActive, now: now())
      return .messages(newest.reversed().map { Self.inbox($0, in: project) })
    case .ackMessage(let id):
      return .acknowledged(Self.receipt(try await ledger.acknowledge(id, by: caller, now: now()), for: caller, in: project))
    case .messageStatus(let id):
      return .status(Self.receipt(try await ledger.status(of: id, askedBy: caller), for: caller, in: project))
    case .sendStatus(let requestID):
      return .status(Self.receipt(try await ledger.status(ofRequest: requestID, askedBy: caller), for: caller, in: project))
    }
  }

  /// A message as the asker sees it: its wire id, its state in the bridge's words, the other party's
  /// current name, and why it waits or failed.
  static func receipt(_ message: LedgerMessage, for asker: AgentRef, in project: MessagingProject) -> MessageReceipt {
    let isSender = message.sender.agentID == asker.agentID
    let peer = isSender
      ? project.book.agent(message.recipient)?.name ?? message.message.recipientName
      : project.book.agent(message.sender.agentID)?.name ?? message.message.senderName
    let detail = message.state.isWaiting ? project.holds[message.recipient]?.senderDescription : message.reason
    return MessageReceipt(id: message.wireID.display, state: bridgeState(message.state), peer: peer, detail: detail)
  }

  static func inbox(_ message: LedgerMessage, in project: MessagingProject) -> InboxMessage {
    InboxMessage(
      id: message.wireID.display, from: project.book.agent(message.sender.agentID)?.name ?? message.message.senderName,
      sentAt: message.createdAt, state: bridgeState(message.state), body: message.body.text)
  }

  /// The ledger's states in the bridge's words (§5's chips).
  static func bridgeState(_ state: SessionMessaging.MessageState) -> AgentBridgeCore.MessageState {
    switch state {
    case .queued, .typing: .waiting
    case .delivered: .delivered
    case .acknowledged: .confirmed
    case .uncertain: .notConfirmed
    case .failed: .failed
    case .expired: .expired
    case .cancelled: .cancelled
    }
  }

  /// What the agent's tool call says when the ledger refused or failed.
  static func refusal(for error: any Error) -> BridgeRefusal {
    if MessagingText.isReadOnly(error) { return BridgeRefusal(.messagesOff, MessagingText.readOnly) }
    return switch error {
    case let refusal as SendRefusal: BridgeRefusal(.refused, refusal.description)
    case let refusal as AcknowledgementRefusal: BridgeRefusal(.refused, refusal.description)
    case let refusal as StatusRefusal: BridgeRefusal(.refused, refusal.description)
    case let refusal as ReadRefusal: BridgeRefusal(.refused, refusal.description)
    case let problem as LedgerProblem: BridgeRefusal(.messagesOff, problem.description)
    default: BridgeRefusal(.refused, "Corc couldn't do that just now. Try again in a moment.")
    }
  }
}
