import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// S2 #2: queued → typing → delivered → acknowledged; uncertain, failed, expired, cancelled; every other
/// transition is refused.
final class LedgerTransitionTests: XCTestCase {
  private let team = Team()
  private let nonce = BodyNonce("0123456789abcdef")!

  private enum Kind: String, CaseIterable {
    case typing, returned, delivered, uncertain, acknowledged, bodyRead, requeued, failed, expired, cancelled
  }

  private let legal: [MessageState: [Kind: MessageState]] = [
    .queued: [.typing: .typing, .failed: .failed, .expired: .expired, .cancelled: .cancelled],
    .typing: [.returned: .queued, .delivered: .delivered, .uncertain: .uncertain, .acknowledged: .acknowledged],
    .delivered: [.acknowledged: .acknowledged],
    .uncertain: [
      .delivered: .delivered, .acknowledged: .acknowledged, .bodyRead: .delivered, .requeued: .queued,
      .cancelled: .cancelled,
    ],
    .acknowledged: [:],
    .failed: [:],
    .expired: [:],
    .cancelled: [:],
  ]

  func testEveryTransitionIsLegalOnlyAsTheStateGraphSays() throws {
    for from in MessageState.allCases {
      for kind in Kind.allCases {
        let (state, id) = try ledger(at: from)
        let expected = legal[from]?[kind]
        do {
          let next = try state.applying(event(kind, id))
          XCTAssertEqual(next.message(id)?.state, expected, "\(from) + \(kind)")
          XCTAssertNotNil(expected, "\(from) + \(kind) should be refused")
        } catch let error as LedgerError {
          guard case .illegal = error else { return XCTFail("\(from) + \(kind): \(error)") }
          XCTAssertNil(expected, "\(from) + \(kind) should be legal")
        }
      }
    }
  }

  func testOnlyTheRecipientAcknowledges() throws {
    let (state, id) = try ledger(at: .delivered)

    XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .acknowledged(id, by: team.carol.ref))))
    XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .acknowledged(id, by: team.alice.ref))))
    let successor = AgentRef(agentID: team.bob.agentID, generation: gen(2))
    XCTAssertEqual(
      try state.applying(LedgerEvent(at: t0, change: .acknowledged(id, by: successor))).message(id)?.state, .acknowledged,
      "a successor acknowledges what its predecessor got")
  }

  func testReasonDependentTransitions() throws {
    let (notRecorded, id) = try ledger(at: .uncertain)
    let rotated = try notRecorded.applying(LedgerEvent(at: t0, change: .requeued(id)))
      .applying(event(.typing, id)).applying(LedgerEvent(at: t0, change: .uncertain(id, .rotated)))
    let bodyLost = try notRecorded.applying(LedgerEvent(at: t0, change: .uncertain(id, .bodyLost)))

    XCTAssertEqual(
      try rotated.applying(LedgerEvent(at: t0, change: .returned(id, detail: "nothing written"))).message(id)?.state, .queued,
      "an attempt a cutover marked rotated, that wrote nothing, goes back to the queue")
    XCTAssertThrowsError(try notRecorded.applying(LedgerEvent(at: t0, change: .returned(id, detail: "x"))))
    XCTAssertEqual(bodyLost.message(id)?.uncertainReason, .bodyLost, "a late preface-only record is a lost body")
    XCTAssertEqual(bodyLost.turns(of: team.bob.agentID).streak, 1, "the late preface's turn counts once")
    XCTAssertThrowsError(try notRecorded.applying(LedgerEvent(at: t0, change: .uncertain(id, .notRecorded))))
    XCTAssertThrowsError(try bodyLost.applying(LedgerEvent(at: t0, change: .uncertain(id, .bodyLost))))
    XCTAssertThrowsError(
      try bodyLost.applying(LedgerEvent(at: t0, change: .acknowledged(id, by: team.bob.ref))),
      "a message whose text never arrived was acknowledged")
    XCTAssertThrowsError(try bodyLost.applying(LedgerEvent(at: t0, change: .bodyRead(id, by: team.carol.ref))))
    let read = try bodyLost.applying(LedgerEvent(at: t0, change: .bodyRead(id, by: team.bob.ref)))
    XCTAssertEqual(read.message(id)?.evidence, .readMessages)
    XCTAssertEqual(read.turns(of: team.bob.agentID).streak, 1, "reading the text started a second turn")
  }

  func testTypingGoesOnlyIntoTheRecipient() throws {
    let (state, id) = try ledger(at: .queued)

    XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .typing(id, into: team.carol.ref, bodyNonce: nonce))))
  }

  func testOneMessageInFlightPerRecipient() throws {
    let (typing, _) = try ledger(at: .typing)
    let second = queued(UUID(), wire: "2b2b2b2b2b2b2b2b")
    let withSecond = try typing.applying(LedgerEvent(at: t0, change: .queued(second)))

    XCTAssertThrowsError(try withSecond.applying(LedgerEvent(at: t0, change: .typing(second.id, into: team.bob.ref, bodyNonce: nonce))))
  }

  func testAMessageEntersOnce() throws {
    let (state, id) = try ledger(at: .queued)
    let original = try XCTUnwrap(state.message(id)?.message)
    let sameRequest = QueuedMessage(
      id: UUID(), wireID: try XCTUnwrap(MessageWireID("3c3c3c3c3c3c3c3c")), requestID: original.requestID,
      sender: original.sender, senderName: original.senderName, recipient: original.recipient,
      recipientName: original.recipientName, body: original.body, hop: 1, expiresAt: original.expiresAt)

    XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .queued(original))))
    XCTAssertThrowsError(try state.applying(LedgerEvent(at: t0, change: .queued(sameRequest))))
  }

  func testAMessageToItsOwnSenderIsRefused() throws {
    let toSelf = QueuedMessage(
      id: UUID(), wireID: try XCTUnwrap(MessageWireID("4d4d4d4d4d4d4d4d")), requestID: UUID(), sender: team.bob.ref,
      senderName: team.bob.name, recipient: team.bob.agentID, recipientName: team.bob.name,
      body: try MessageBody.make("hi").get(), hop: 1, expiresAt: t0.addingTimeInterval(60))

    XCTAssertThrowsError(try MessageLedgerState.empty.applying(LedgerEvent(at: t0, change: .queued(toSelf))))
  }

  func testAnOpenWireIDIsNotReusedForTheSameRecipient() throws {
    let (open, _) = try ledger(at: .delivered)
    let (closed, _) = try ledger(at: .acknowledged)
    let reuse = queued(UUID(), wire: "1a1a1a1a1a1a1a1a")

    XCTAssertThrowsError(try open.applying(LedgerEvent(at: t0, change: .queued(reuse))))
    XCTAssertNoThrow(try closed.applying(LedgerEvent(at: t0, change: .queued(reuse))))
  }

  func testAnUnknownEventVersionIsRefused() throws {
    let event = LedgerEvent(version: 2, at: t0, change: .expired(UUID()))

    XCTAssertThrowsError(try MessageLedgerState.empty.applying(event)) { error in
      XCTAssertEqual(error as? LedgerError, .unsupportedVersion(revision: 1, version: 2))
    }
  }

  func testEveryEventRoundTripsThroughItsFileForm() throws {
    let id = UUID()
    let changes: [LedgerChange] = [
      .queued(queued(id, wire: "1a1a1a1a1a1a1a1a")), .typing(id, into: team.bob.ref, bodyNonce: nonce), .returned(id, detail: "held"),
      .delivered(id, .search), .delivered(id, .readMessages), .uncertain(id, .enterWithheld),
      .uncertain(id, .interrupted), .acknowledged(id, by: team.bob.ref), .bodyRead(id, by: team.bob.ref),
      .requeued(id), .failed(id, .projectClosed), .expired(id), .cancelled(id),
      .ownerPrompted(team.bob.agentID), .keepDelivering(team.bob.agentID),
    ]

    for change in changes {
      let event = LedgerEvent(at: t0.addingTimeInterval(0.1234), change: change)
      XCTAssertEqual(try LedgerEvent.decode(try event.encoded(), revision: 1), event)
    }
  }

  // MARK: Helpers

  private func queued(_ id: UUID, wire: String) -> QueuedMessage {
    QueuedMessage(
      id: id, wireID: MessageWireID(wire)!, requestID: UUID(), sender: team.alice.ref, senderName: team.alice.name,
      recipient: team.bob.agentID, recipientName: team.bob.name, body: try! MessageBody.make("Review it.").get(),
      hop: 1, expiresAt: t0.addingTimeInterval(86_400))
  }

  private func event(_ kind: Kind, _ id: UUID) -> LedgerEvent {
    let change: LedgerChange
    switch kind {
    case .typing: change = .typing(id, into: team.bob.ref, bodyNonce: nonce)
    case .returned: change = .returned(id, detail: "nothing written")
    case .delivered: change = .delivered(id, .promptRecord)
    case .uncertain: change = .uncertain(id, .notRecorded)
    case .acknowledged: change = .acknowledged(id, by: team.bob.ref)
    case .bodyRead: change = .bodyRead(id, by: team.bob.ref)
    case .requeued: change = .requeued(id)
    case .failed: change = .failed(id, .recipientGone)
    case .expired: change = .expired(id)
    case .cancelled: change = .cancelled(id)
    }
    return LedgerEvent(at: t0, change: change)
  }

  /// A ledger holding one message (wire id 1a1a1a1a1a1a1a1a, alice → bob), brought to `target` by legal steps.
  private func ledger(at target: MessageState) throws -> (MessageLedgerState, UUID) {
    let id = UUID()
    let path: [Kind]
    switch target {
    case .queued: path = []
    case .typing: path = [.typing]
    case .delivered: path = [.typing, .delivered]
    case .acknowledged: path = [.typing, .delivered, .acknowledged]
    case .uncertain: path = [.typing, .uncertain]
    case .failed: path = [.failed]
    case .expired: path = [.expired]
    case .cancelled: path = [.cancelled]
    }
    let start = try MessageLedgerState.empty.applying(LedgerEvent(at: t0, change: .queued(queued(id, wire: "1a1a1a1a1a1a1a1a"))))
    let state = try path.reduce(start) { try $0.applying(event($1, id)) }
    XCTAssertEqual(state.message(id)?.state, target)
    return (state, id)
  }
}
