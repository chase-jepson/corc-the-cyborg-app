import AgentStateCore
import Foundation

/// A message as it entered the ledger: everything that never changes about it.
public struct QueuedMessage: Sendable, Equatable {
  public let id: UUID
  public let wireID: MessageWireID
  /// The sender's request: the same request sent twice is one message (a retried tool call). Internal:
  /// never shown to an agent (`read_messages`, `message_status`), so no agent learns another's key.
  let requestID: UUID
  public let sender: AgentRef
  /// The sender's display name when it sent, for the preface and the Messages list.
  public let senderName: String
  public let recipient: AgentID
  public let recipientName: String
  public let body: MessageBody
  /// 1 for a send in a turn the owner started; the starting message's hop + 1 in a message turn (A13).
  public let hop: Int
  public let expiresAt: Date
  /// The failed or expired message this one sends again (Chase's Send Again, `MessageLedger.resend`); nil for
  /// an agent's own send. The original keeps its state; the fold links it back (`LedgerMessage.resentAs`).
  public let resentFrom: UUID?

  init(
    id: UUID, wireID: MessageWireID, requestID: UUID, sender: AgentRef, senderName: String, recipient: AgentID,
    recipientName: String, body: MessageBody, hop: Int, expiresAt: Date, resentFrom: UUID? = nil
  ) {
    self.id = id
    self.wireID = wireID
    self.requestID = requestID
    self.sender = sender
    self.senderName = senderName
    self.recipient = recipient
    self.recipientName = recipientName
    self.body = body
    self.hop = hop
    self.expiresAt = Date(epochMilliseconds: expiresAt.epochMilliseconds)
    self.resentFrom = resentFrom
  }
}

/// How Corc knows the recipient got a message (A11): never "a turn started", always the
/// recipient's own record of the prompt holding the message's wire id and the attempt's body nonce.
public enum DeliveryEvidence: String, Codable, Sendable, Equatable {
  /// The record arrived as it happened (Claude's `UserPromptSubmit`, a Codex rollout user message).
  case promptRecord
  /// A search of the recipient's files found it (launch recovery, Retry).
  case search
  /// The recipient fetched it with `read_messages` after its body was lost or not confirmed.
  case readMessages
}

/// Why a typed message is not confirmed. It is never typed again on its own; Retry searches first.
public enum UncertainReason: String, Codable, Sendable, Equatable, CustomStringConvertible {
  /// The recipient did not record the prompt in time.
  case notRecorded
  /// The pastes went in, and the guard held the Enter back (§3.5).
  case enterWithheld
  /// Corc stopped while the message was being typed, and the search after launch did not find it.
  case restarted
  /// The session rotated while the message was being typed.
  case rotated
  /// The recipient recorded the preface without the body: the body paste never arrived.
  case bodyLost
  /// The injector threw: it may have written part of the message. Searched before any re-type.
  case interrupted

  public var description: String {
    switch self {
    case .notRecorded: "Corc couldn't confirm the session got it"
    case .enterWithheld: "Corc pasted it but didn't press Enter"
    case .restarted: "Corc restarted while typing it"
    case .rotated: "the session rotated while it was being typed"
    case .bodyLost: "the session got the note but not the message text"
    case .interrupted: "Corc was interrupted while typing it"
    }
  }
}

/// Why the guard held the Enter back (`UncertainReason.enterWithheld`), as the injector said it (lane-paste
/// R3): a short code that names the kind of reason and never changes with the wording, and the injector's
/// own sentence. Kept in the ledger's `uncertain` event, so a tester and the owner's row can show it. Both
/// are cleaned on the way in and on the way back from the journal: the code to letters and digits, the
/// sentence to one line.
public struct WithheldEnter: Sendable, Equatable {
  public static let codeCharacters = 40

  public let code: String
  public let detail: String
  /// When the pane's screen held it: what the screen rule's last look showed (lane-prec). Nil otherwise.
  public let look: WithheldLook?

  public init(code: String, detail: String, look: WithheldLook? = nil) {
    self.code = Self.plainWord(code)
    self.detail = MessageLedger.oneLine(detail)
    self.look = look
  }

  /// `text` as ASCII letters and digits only, at most `codeCharacters` of them.
  static func plainWord(_ text: String) -> String {
    String(text.unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }
      .prefix(codeCharacters).map(Character.init))
  }
}

/// What the screen rule's last look showed when it held the Enter back (lane-prec; AgentSignalsCore's
/// `ScreenLook`): named numbers, flags and words — counts, geometry and enum names, never a screen row's
/// text, never the message. Kept in the ledger's `uncertain` event beside the code, under `look`, for a
/// tester; no row shows it. Cleaned on the way in and on the way back from the journal: every name and word
/// to ASCII letters and digits (`WithheldEnter.codeCharacters` at most), at most `maxEntries` of each kind.
public struct WithheldLook: Sendable, Equatable, Codable {
  public static let maxEntries = 96

  public let numbers: [String: Int]
  public let flags: [String: Bool]
  public let words: [String: String]

  public init(numbers: [String: Int], flags: [String: Bool], words: [String: String]) {
    self.numbers = Self.cleaned(numbers) { $0 }
    self.flags = Self.cleaned(flags) { $0 }
    self.words = Self.cleaned(words, WithheldEnter.plainWord)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      numbers: try container.decodeIfPresent([String: Int].self, forKey: .numbers) ?? [:],
      flags: try container.decodeIfPresent([String: Bool].self, forKey: .flags) ?? [:],
      words: try container.decodeIfPresent([String: String].self, forKey: .words) ?? [:])
  }

  private static func cleaned<Value>(_ entries: [String: Value], _ clean: (Value) -> Value) -> [String: Value] {
    var kept: [String: Value] = [:]
    for name in entries.keys.sorted() where kept.count < maxEntries {
      let plain = WithheldEnter.plainWord(name)
      if !plain.isEmpty, kept[plain] == nil, let value = entries[name] { kept[plain] = clean(value) }
    }
    return kept
  }
}

/// Why a waiting message failed.
public enum FailureReason: String, Codable, Sendable, Equatable, CustomStringConvertible {
  case recipientGone
  case projectClosed

  public var description: String {
    switch self {
    case .recipientGone: "the recipient is gone"
    case .projectClosed: "its project closed"
    }
  }
}

/// One change to a project's message ledger.
public enum LedgerChange: Sendable, Equatable {
  /// Sent: stored and waiting. Nothing has reached the recipient.
  case queued(QueuedMessage)
  /// Write-ahead: Corc is about to type the message into this generation of the recipient, with
  /// this attempt's body nonce. Written before the first byte, so a crash after it reads as "maybe
  /// typed" — searched, never re-typed.
  case typing(UUID, into: AgentRef, bodyNonce: BodyNonce)
  /// The injector wrote nothing (it refused, or the pane's state changed under its lock): waiting again.
  /// Also from not confirmed when a cutover marked the attempt `rotated` before the injector said it
  /// wrote nothing: the message then goes to the successor.
  case returned(UUID, detail: String)
  /// The recipient's own record holds the wire id.
  case delivered(UUID, DeliveryEvidence)
  /// Not confirmed. `why` is the injector's reason for an Enter it held back; nil for every other reason.
  case uncertain(UUID, UncertainReason, why: WithheldEnter? = nil)
  /// The recipient called `ack_message`.
  case acknowledged(UUID, by: AgentRef)
  /// The recipient fetched a not-confirmed message's text with `read_messages`: it has the text now.
  case bodyRead(UUID, by: AgentRef)
  /// Retry of a not-confirmed message whose search found nothing: the owner chose to type it again.
  case requeued(UUID)
  case failed(UUID, FailureReason)
  case expired(UUID)
  case cancelled(UUID)
  /// The owner prompted this agent after message-started turns: its reply chain and its run of message
  /// turns start over (A13).
  case ownerPrompted(AgentID)
  /// The owner clicked Keep Delivering: the run of message turns starts over; the reply chain does not.
  case keepDelivering(AgentID)
  /// A won cutover (I3, review-f2 A3): no generation of the agent below this one is ever typed into
  /// again, whatever a pane still shows until adopt.
  case generationFloor(AgentID, Generation)
}

/// One ledger event: a version, a time and a change. A fold refuses a version this build does not know.
public struct LedgerEvent: Sendable, Equatable {
  public static let currentVersion = 1

  public let version: Int
  /// Kept to the millisecond, the precision it is stored with.
  public let at: Date
  public let change: LedgerChange

  public init(at: Date, change: LedgerChange) {
    self.init(version: Self.currentVersion, at: at, change: change)
  }

  init(version: Int, at: Date, change: LedgerChange) {
    self.version = version
    self.at = Date(epochMilliseconds: at.epochMilliseconds)
    self.change = change
  }
}

extension Date {
  /// Whole milliseconds since 1970, rounded to the nearest.
  var epochMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }

  init(epochMilliseconds: Int64) {
    self.init(timeIntervalSince1970: Double(epochMilliseconds) / 1000)
  }
}
