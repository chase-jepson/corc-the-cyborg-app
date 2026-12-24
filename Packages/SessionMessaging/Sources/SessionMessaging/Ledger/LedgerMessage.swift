import AgentStateCore
import Foundation

/// Where a message is (plan §3.9, §5).
///
/// ```text
/// queued ─► typing ─► delivered ─► acknowledged
///   ▲  ▲      │  │                     ▲
///   │  └──────┘  └─► uncertain ────────┤ (late record or search → delivered)
///   │ returned        │
///   └── requeued ─────┘ (Retry, after a search found nothing)
/// queued → failed · expired · cancelled;  uncertain → cancelled
/// ```
public enum MessageState: String, Codable, Sendable, Equatable, CaseIterable {
  case queued
  case typing
  case delivered
  case acknowledged
  case uncertain
  case failed
  case expired
  case cancelled

  /// Waiting to reach the recipient: counts toward its waiting limit.
  public var isWaiting: Bool { self == .queued || self == .typing }

  /// Still tied to the recipient: its wire id stays unique among these, its record can still arrive,
  /// and it can still be acknowledged.
  public var isOpen: Bool { self == .queued || self == .typing || self == .delivered || self == .uncertain }

  /// The chip in the Messages list.
  public var label: String {
    switch self {
    case .queued, .typing: "Waiting"
    case .delivered: "Delivered"
    case .acknowledged: "Confirmed"
    case .uncertain: "Not confirmed"
    case .failed: "Failed"
    case .expired: "Expired"
    case .cancelled: "Cancelled"
    }
  }
}

/// One typing attempt: into which generation, with which body nonce, and when its write-ahead record was
/// made.
public struct DeliveryAttemptRecord: Sendable, Equatable {
  public let recipient: AgentRef
  public let bodyNonce: BodyNonce
  public let at: Date

  /// What the recipient's record must hold for this attempt to count as delivered.
  public func markers(of wireID: MessageWireID) -> DeliveryMarkers {
    DeliveryMarkers(wireID: wireID, bodyNonce: bodyNonce)
  }
}

/// A message and what has happened to it, folded from the ledger.
public struct LedgerMessage: Sendable, Equatable, Identifiable {
  public let message: QueuedMessage
  public let createdAt: Date
  public internal(set) var state: MessageState
  public internal(set) var attempts: Int
  public internal(set) var lastAttempt: DeliveryAttemptRecord?
  /// Every attempt that may have written into the pane, oldest first: each that left `typing` any way but back
  /// to the queue (`returned`, nothing written). Folded, not stored. Send Again searches them all.
  public internal(set) var typedAttempts: [DeliveryAttemptRecord] = []
  public internal(set) var deliveredAt: Date?
  public internal(set) var evidence: DeliveryEvidence?
  public internal(set) var acknowledgedAt: Date?
  public internal(set) var uncertainReason: UncertainReason? {
    didSet { if uncertainReason != .enterWithheld { withheldEnter = nil } }
  }
  /// Why the guard held the Enter back, while `uncertainReason` is `enterWithheld` and the injector said
  /// (lane-paste R3): its code and its sentence, for the row and for a tester.
  public internal(set) var withheldEnter: WithheldEnter?
  public internal(set) var failureReason: FailureReason?
  /// The message that sends this failed or expired one again (Chase's Send Again): at most one. This one stays
  /// as it closed.
  public internal(set) var resentAs: UUID?
  public internal(set) var updatedAt: Date

  init(message: QueuedMessage, createdAt: Date) {
    self.message = message
    self.createdAt = createdAt
    state = .queued
    attempts = 0
    updatedAt = createdAt
  }

  public var id: UUID { message.id }
  public var wireID: MessageWireID { message.wireID }
  public var sender: AgentRef { message.sender }
  public var recipient: AgentID { message.recipient }
  public var body: MessageBody { message.body }
  public var hop: Int { message.hop }

  /// The reason a Not confirmed or Failed chip shows, in plain words.
  public var reason: String? {
    switch state {
    case .uncertain: uncertainReason?.description
    case .failed: failureReason?.description
    default: nil
    }
  }
}

/// Why a ledger could not be read or folded. `description` is the plain reason.
public enum LedgerError: Error, Equatable, Sendable, CustomStringConvertible {
  /// An event in a format this build does not know (a newer Corc wrote it).
  case unsupportedVersion(revision: UInt64, version: Int)
  case unreadable(revision: UInt64, reason: String)
  /// An event that cannot follow the ones before it: an illegal transition.
  case illegal(revision: UInt64, reason: String)
  /// Records handed to `folding` must start right after the state's revision.
  case outOfOrder(expected: UInt64, found: UInt64)

  public var description: String {
    switch self {
    case .unsupportedVersion(let revision, let version):
      "Message entry \(revision) is in format \(version), which this version of Corc can't read."
    case .unreadable(let revision, let reason): "Message entry \(revision) can't be read: \(reason)."
    case .illegal(let revision, let reason): "Message entry \(revision) doesn't fit: \(reason)."
    case .outOfOrder(let expected, let found): "Expected message entry \(expected), found \(found)."
    }
  }
}
