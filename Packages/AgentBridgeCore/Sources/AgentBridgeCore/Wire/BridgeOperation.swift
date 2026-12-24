import AgentStateCore
import Foundation

/// What an agent asks Corc through its `commandos` MCP tool (plan §3.9, §5). One case per tool;
/// the caller is not part of it — the bridge proves who calls from the socket peer (A12).
public enum BridgeOperation: Sendable, Equatable {
  /// The other agents in the caller's project.
  case listSessions
  /// `to`: a current name, a former name of that agent in the project, or its agent id.
  case sendMessage(to: String, body: String)
  /// The caller's delivered-but-unconfirmed messages.
  case readMessages
  /// The caller confirms it handled a message.
  case ackMessage(id: String)
  /// The state of a message the caller sent, by its message id.
  case messageStatus(id: String)
  /// The state of the caller's own send, by the request id its `send_message` call carried — the id a
  /// send that got no answer names, so the agent can check before it sends again (S2 looks it up by
  /// sender and request id).
  case sendStatus(requestID: UUID)

  /// The wire and tool name.
  public var name: String {
    switch self {
    case .listSessions: BridgeTool.listSessions.rawValue
    case .sendMessage: BridgeTool.sendMessage.rawValue
    case .readMessages: BridgeTool.readMessages.rawValue
    case .ackMessage: BridgeTool.ackMessage.rawValue
    case .messageStatus, .sendStatus: BridgeTool.messageStatus.rawValue
    }
  }
}

/// The five tools of the `commandos` MCP server. The app pre-approves each by its exact qualified name
/// in `permissions.allow` (A21) — never a wildcard.
public enum BridgeTool: String, Sendable, CaseIterable {
  case listSessions = "list_sessions"
  case sendMessage = "send_message"
  case readMessages = "read_messages"
  case ackMessage = "ack_message"
  case messageStatus = "message_status"

  /// The MCP server name in Claude's `--mcp-config` and Codex's `mcp_servers` table.
  public static let serverName = "commandos"

  /// `mcp__commandos__<tool>`: how Claude names the tool in permission rules.
  public var qualifiedName: String { "mcp__\(Self.serverName)__\(rawValue)" }
}

/// A message's state as an agent sees it (plan §5): the ledger's states (S2) in plain words.
public enum MessageState: String, Sendable, Codable, CaseIterable {
  /// Stored; Corc types it at the recipient's next pause.
  case waiting
  /// Typed in, and the recipient's prompt record holds its id (A11).
  case delivered
  /// The recipient called `ack_message`.
  case confirmed
  /// Typed in, but no record of it came; Corc never re-types it on its own.
  case notConfirmed = "not_confirmed"
  case failed
  case expired
  case cancelled
}

/// One other agent in the caller's project.
public struct SessionEntry: Sendable, Equatable, Codable {
  /// The current pane name (`claude·personal·opus 2`).
  public let name: String
  public let agentID: String
  public let provider: String
  /// What it is doing, in plain words ("working", "at its prompt").
  public let status: String
  public let formerNames: [String]

  public init(name: String, agentID: String, provider: String, status: String, formerNames: [String] = []) {
    self.name = name
    self.agentID = agentID
    self.provider = provider
    self.status = status
    self.formerNames = formerNames
  }

  enum CodingKeys: String, CodingKey {
    case name, provider, status
    case agentID = "agent_id"
    case formerNames = "former_names"
  }
}

/// Where a message stands, for the sender or the recipient.
public struct MessageReceipt: Sendable, Equatable, Codable {
  /// The wire id (8+ hex characters, A11).
  public let id: String
  public let state: MessageState
  /// The other party's current name.
  public let peer: String?
  /// Why it waits or failed, in plain words.
  public let detail: String?

  public init(id: String, state: MessageState, peer: String? = nil, detail: String? = nil) {
    self.id = id
    self.state = state
    self.peer = peer
    self.detail = detail
  }
}

/// A message sent to the caller that it has not confirmed.
public struct InboxMessage: Sendable, Equatable, Codable {
  public let id: String
  /// The sender's current name.
  public let from: String
  public let sentAt: Date
  public let state: MessageState
  public let body: String

  public init(id: String, from: String, sentAt: Date, state: MessageState, body: String) {
    self.id = id
    self.from = from
    self.sentAt = sentAt
    self.state = state
    self.body = body
  }

  enum CodingKeys: String, CodingKey {
    case id, from, state, body
    case sentAt = "sent_at"
  }
}

/// One request as it arrives on the socket: the operation, the agent generation it CLAIMS to come
/// from (proved against the socket peer before anything is served, A12), and its request id.
public struct BridgeRequest: Sendable, Equatable {
  public let claimed: AgentRef
  public let operation: BridgeOperation
  /// New for each tool call. A transport retry of the same call sends the same id, so the ledger can
  /// recognize a repeated send (S2's request-id dedupe) instead of storing it twice.
  public let requestID: UUID

  public init(claimed: AgentRef, operation: BridgeOperation, requestID: UUID) {
    self.claimed = claimed
    self.operation = operation
    self.requestID = requestID
  }
}

/// One verified call, as the app's handler sees it.
public struct BridgeCall: Sendable, Equatable {
  public let operation: BridgeOperation
  /// The caller, proved from the socket peer's process tree — not merely claimed (A12, I3).
  public let caller: AgentRef
  public let requestID: UUID

  public init(operation: BridgeOperation, caller: AgentRef, requestID: UUID) {
    self.operation = operation
    self.caller = caller
    self.requestID = requestID
  }
}

/// The app's answer to one operation.
public enum BridgeResult: Sendable, Equatable {
  case sessions(caller: String, others: [SessionEntry])
  case sent(MessageReceipt)
  case messages([InboxMessage])
  case acknowledged(MessageReceipt)
  case status(MessageReceipt)
}

/// Why a call was not served, with the plain sentence the agent sees.
public struct BridgeRefusal: Error, Sendable, Equatable, Codable {
  public enum Code: String, Sendable, Codable {
    /// The helper could not reach the socket: Corc is not running, or not for this data folder.
    case notReachable = "not_reachable"
    /// No answer within the request timeout.
    case timedOut = "timed_out"
    /// The caller is not a session this Corc runs, or claims an agent whose process tree it is
    /// not in (A12, I3).
    case unknownCaller = "unknown_caller"
    case rateLimited = "rate_limited"
    /// The request is malformed, too large, or of another version.
    case badRequest = "bad_request"
    /// Messages are off for this session (the setting, or a second Corc).
    case messagesOff = "messages_off"
    /// The app refused the operation itself (loop guard, unknown recipient, …); `message` says why.
    case refused
    /// The reply could not be read.
    case badReply = "bad_reply"
  }

  public let code: Code
  public let message: String

  public init(_ code: Code, _ message: String) {
    self.code = code
    self.message = message
  }

  public static let notReachable = BridgeRefusal(.notReachable, "Corc is not reachable.")
  public static let timedOut = BridgeRefusal(.timedOut, "Corc did not answer in time. Try again in a moment.")
  public static let unknownCaller = BridgeRefusal(
    .unknownCaller, "Corc can't confirm this session is one it runs, so messages are off here.")
  public static let rateLimited = BridgeRefusal(
    .rateLimited, "Too many Corc requests from this session. Wait a minute, then try again.")
  public static let badReply = BridgeRefusal(.badReply, "Corc sent an answer this helper can't read.")
  /// The answer would pass the response cap (`BridgeWire.maximumResponseBytes`).
  public static let tooMuchToReturn = BridgeRefusal(.refused, "Corc has too many messages to return at once.")

  /// A send whose request went out but whose answer never came: it may have been stored. The sentence
  /// names the call's request id, which `message_status` takes.
  static func sendMayHaveSucceeded(_ code: Code, requestID: UUID) -> BridgeRefusal {
    let opening = code == .timedOut ? "Corc did not answer in time." : "Corc stopped answering."
    return BridgeRefusal(
      code,
      opening + " The message may have been sent — check message_status \(requestID.uuidString.lowercased()) before sending again.")
  }
}
