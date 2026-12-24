import AgentStateCore
import Foundation

/// What the injector did with an attempt (§3.5). It returns `notWritten` only when no byte reached the
/// pane; once one did, `submitted` or `enterWithheld`. A throw means the outcome is unknown.
public enum InjectionResult: Sendable, Equatable {
  /// Both pastes and the guarded Enter went in. Delivered once the recipient records the prompt.
  case submitted
  /// The pastes went in and the guard held the Enter back: not confirmed, never retyped on its own. The
  /// injector's sentence, and its code for the ledger's event (`WithheldEnter`); `look`, when the pane's
  /// screen held it.
  case enterWithheld(String, code: String, look: WithheldLook? = nil)
  /// Nothing reached the pane: the message waits again.
  case notWritten(String)
}

/// Why a delivery change was refused.
public enum DeliveryRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  case unknownMessage
  /// The attempt is stamped with a generation that is not the recipient's active one (I3).
  case staleGeneration(stamped: Generation, active: Generation?)
  case wrongState(MessageState)
  /// Another message to this recipient is being typed: one in flight per recipient.
  case recipientBusy
  case expired

  public var description: String {
    switch self {
    case .unknownMessage: "There is no such message."
    case .staleGeneration: "The session changed before Corc could type the message."
    case .wrongState(let state): "The message is \(state.label.lowercased())."
    case .recipientBusy: "Another message is being typed into that session."
    case .expired: "The message expired."
    }
  }
}

/// Why `ack_message` confirmed nothing. `description` is what the agent's tool call returns.
public enum AcknowledgementRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  case notFound(String)
  /// The recipient got the preface without the body: it must fetch the text before it confirms.
  case bodyNotArrived

  public var description: String {
    switch self {
    case .notFound(let wire): "No message \(wire.prefix(40)) was sent to you."
    case .bodyNotArrived: "The message text didn't arrive — call read_messages to get it, then ack."
    }
  }
}

/// One page of `read_messages`.
public struct MessagePage: Sendable, Equatable {
  public let messages: [LedgerMessage]
  /// What to pass as `after` for the next page; nil on the last one.
  public let next: MessageCursor?
}

/// Where a `read_messages` walk stopped: `c-` and the id of the last message the page returned. Never a
/// bare message id, so an agent can't pass one for the other. A walk follows the queue order: a message
/// delivered behind the cursor while the walk is under way is missed by that walk, and shows in a fresh
/// read without `after`.
public struct MessageCursor: Hashable, Sendable, CustomStringConvertible {
  static let prefix = "c-"

  let messageID: UUID

  init(after messageID: UUID) {
    self.messageID = messageID
  }

  /// nil unless `string` is `c-` and a UUID.
  public init?(_ string: String) {
    guard string.hasPrefix(Self.prefix), let id = UUID(uuidString: String(string.dropFirst(Self.prefix.count))) else {
      return nil
    }
    messageID = id
  }

  public var description: String { Self.prefix + messageID.uuidString.lowercased() }
}

/// Why `message_status` found nothing. `description` is what the agent's tool call returns.
public enum StatusRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  case noMessage(String)
  case noRequest

  public var description: String {
    switch self {
    case .noMessage(let id): "No message \(id.prefix(40)) was sent by or to you."
    case .noRequest: "No message with that request id was stored."
    }
  }
}

/// Why `read_messages` returned nothing. `description` is what the agent's tool call returns.
public enum ReadRefusal: Error, Equatable, Sendable, CustomStringConvertible {
  /// The cursor isn't one this agent's walk returned (or isn't a cursor at all). An empty page would read
  /// as "nothing to read", so it is refused instead.
  case unknownCursor

  public var description: String {
    "That cursor isn't one of your messages — call read_messages without `after`."
  }
}

public enum RetryOutcome: Sendable, Equatable {
  /// The search found the recipient's record: it was delivered after all. Nothing is typed.
  case delivered(LedgerMessage)
  /// The search found nothing: it waits to be typed again.
  case requeued(LedgerMessage)
  /// The records could not be searched, so nothing changed (`evenIfUnchecked` types it again anyway).
  case notChecked(String)
}

/// What launch recovery did with the messages that were being typed when Corc stopped.
public struct RecoveryReport: Sendable, Equatable {
  public let delivered: [LedgerMessage]
  public let uncertain: [LedgerMessage]
}

/// The messages of an agent at a won cutover (I2).
public struct CutoverMessages: Sendable, Equatable {
  /// Delivered or not confirmed, and not acknowledged: listed in the successor's kickoff and readable
  /// with `read_messages`. Never typed again.
  public let unconfirmed: [LedgerMessage]
  /// Waiting messages: never typed, so they go to the successor.
  public let waiting: [LedgerMessage]
  /// Being typed into the predecessor at the cutover: now not confirmed (`UncertainReason.rotated`).
  public let interrupted: [LedgerMessage]

  /// One line per unconfirmed message, for the kickoff: id, sender and first line.
  public var kickoffLines: [String] {
    unconfirmed.map { "\($0.wireID.display) from \($0.message.senderName): \($0.body.firstLine)" }
  }
}
