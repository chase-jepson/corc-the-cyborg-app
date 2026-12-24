import AgentStateCore
import Foundation

/// A recipient pane as the delivery loop sees it right now. The App builds it from the pane, its
/// lineage and its injection verdict (AgentSignalsCore), and maps the verdict's hold to `DeliveryHold`.
public struct RecipientStatus: Sendable, Equatable {
  public let agent: AgentID
  /// The agent's active generation, or nil while no live pane runs it (it is starting or relaunching).
  public let activeGeneration: Generation?
  public let provider: MessagingProvider
  /// The ACTIVE generation's Codex pane has finished a turn (its own `task_complete` seen): a successor
  /// waits for its own first turn, whatever its predecessor did. Before that it gets no automatic write
  /// (I25); Claude panes ignore this. A pane that resumed a conversation counts too: its first turn is long past, and its wait until Corc reads its input box stands in `readiness`, in true words (#89).
  public let hasFinishedFirstTurn: Bool
  /// The pane's injection verdict.
  public let readiness: DeliveryReadiness

  public init(
    agent: AgentID, activeGeneration: Generation?, provider: MessagingProvider, hasFinishedFirstTurn: Bool,
    readiness: DeliveryReadiness
  ) {
    self.agent = agent
    self.activeGeneration = activeGeneration
    self.provider = provider
    self.hasFinishedFirstTurn = hasFinishedFirstTurn
    self.readiness = readiness
  }
}

public enum DeliveryReadiness: Sendable, Equatable {
  /// At a prompt, with every rule of the verdict met (§3.4).
  case ready
  case hold(DeliveryHold)
}

/// Why the next message waits. `description` is the `✉` badge's hover (§5).
public enum DeliveryHold: Sendable, Equatable, CustomStringConvertible {
  case agentWorking
  case userTyping
  case rotationInProgress
  case usageLimit
  case contextFull
  case lastTurnFailed
  /// The pane's write gate holds its writes (A17): a version Corc can't read, or a change its self-check found.
  case automationPaused
  /// Corc couldn't confirm its last input there (the breaker is open).
  case inputUnconfirmed
  case notRunning
  /// A Codex pane before its first finished turn (I25).
  case waitingForFirstTurn
  /// A session resumed from an earlier conversation, before Corc has read its empty input box (#89). The same wait as `waitingForFirstTurn`, in words that are true of a conversation with turns.
  case inputBoxNotSeen
  /// Too many message-started turns in a row with no owner prompt (A13).
  case messageTurnsInARow(Int)
  /// The owner scrolled a Claude lead up: the region proof of its bottom is gone until its next turn (CT-176).
  case leadScrolledUp
  /// A fresh session that lost Plan mode waits for the owner: a message would start a turn in default mode (CX8).
  case planModeNotCarried
  /// Another reason the verdict gave, in its own words. Shown as a phrase like the others (see
  /// `description`).
  case other(String)

  public var description: String {
    switch self {
    case .agentWorking: "agent is working"
    case .userTyping: "you are typing in this session"
    case .rotationInProgress: "rotation in progress"
    case .usageLimit: "usage limit"
    case .contextFull: "context full"
    case .lastTurnFailed: "the last turn ended with an error"
    case .automationPaused: "automation is paused in this session"
    case .inputUnconfirmed: "Corc couldn't confirm its last input"
    case .notRunning: "the session isn't running"
    case .waitingForFirstTurn: "waiting for this session's first turn"
    case .inputBoxNotSeen: "Corc hasn't seen this session's input box yet. Show the pane if this stays"
    case .messageTurnsInARow(let count): "\(count) message turns in a row"
    case .leadScrolledUp: "This session was scrolled up, so its messages wait for its next turn"
    case .planModeNotCarried: "Plan mode didn't carry over, so messages wait until you type in this session. Deliver Now sends one anyway"
    case .other(let reason): Self.phrase(reason)
    }
  }

  /// The hold as the SENDING agent reads it in `message_status`: "This session" would name the sender's own.
  public var senderDescription: String {
    switch self {
    case .leadScrolledUp: "the recipient's session was scrolled up; the message goes in after its next turn"
    case .planModeNotCarried: "Plan mode didn't carry over to the recipient's session; the message goes in after its owner types there"
    case .inputBoxNotSeen: "Corc hasn't seen the recipient's input box yet; the message goes in once it has"
    default: description
    }
  }

  /// Every caller ends a hold with its own period ("1 message waits: ….", "Not delivered: …."), so a reason
  /// given as a whole sentence — a reads-only reason is one — drops its own (review-f2 B4): no text ends
  /// "..".
  private static func phrase(_ reason: String) -> String {
    var text = Substring(reason)
    while let last = text.last, last == "." || last.isWhitespace { text = text.dropLast() }
    return String(text)
  }
}

/// One delivery, stamped with the generation it may be typed into (I3). Data only: the App's messaging
/// service builds the preface with AgentSignalsCore's `PromptLine.messagePreface(id: wireID.display,
/// sender: senderName)` — the one preface template — and frames the body with `bodyNonce`.
public struct MessageAttempt: Sendable, Equatable {
  public let messageID: UUID
  public let wireID: MessageWireID
  public let recipient: AgentRef
  /// The sender's display name when it sent, for the preface. The preface builder cuts it to its safe
  /// alphabet.
  public let senderName: String
  /// Write 1b: the body, cleaned and not yet framed. The injector frames it with this attempt's
  /// `bodyNonce` (AgentSignalsCore) and pastes it after the preface.
  public let body: String
  /// Fresh for this attempt: the ledger's typing record holds it, and the recipient's record must hold
  /// it with the wire id for the message to count as delivered.
  public let bodyNonce: BodyNonce

  init(message: LedgerMessage, into recipient: AgentRef, bodyNonce: BodyNonce) {
    messageID = message.id
    wireID = message.wireID
    self.recipient = recipient
    senderName = message.message.senderName
    body = message.body.text
    self.bodyNonce = bodyNonce
  }

  /// What the recipient's record must hold for this attempt to count as delivered.
  public var markers: DeliveryMarkers { DeliveryMarkers(wireID: wireID, bodyNonce: bodyNonce) }
}
