import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the recipient adapters produce a TYPED transport outcome; the 5a
/// `DeliveryStateMachine` owns truth. Every test here runs against a FAKE transport — no real CLI,
/// no session launch, no login (orchestrator ruling: 5c-offline spends zero provider usage).
final class RecipientAdapterTests: XCTestCase {
  // MARK: - Fixtures

  private func makeEnvelope(
    generation: UInt64 = 1, expiresAt: Date? = nil
  ) -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "orchestrator",
      recipientRole: "executor", recipientGeneration: generation,
      createdAt: Date(timeIntervalSince1970: 1000), expiresAt: expiresAt,
      idempotencyKey: UUID(), body: "COMMANDOS-MSG: hello")
  }

  private func makeTarget(generation: UInt64 = 1) -> TargetSessionDescriptor {
    TargetSessionDescriptor(
      recipientRole: "executor", recipientGeneration: generation, homeLabel: "claude-personal")
  }

  private let clock = Date(timeIntervalSince1970: 2000)
  private var deadline: Date { clock.addingTimeInterval(30) }

  // MARK: - Mutation 1: transport acceptance is NEVER an acknowledged delivery.

  func testAdapterReportsAcceptedNoAckWhenTransportAcceptsButNeverAcks() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    // The fake transport ACCEPTS the payload but the recipient never drops an ack.
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: nil)
    let adapter = ClaudeCrossSessionAdapter(transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    XCTAssertEqual(
      outcome, .acceptedNoAck(nonce: nonce),
      "transport acceptance without a validated ack is AcceptedByTransport, never acknowledged")
  }

  // MARK: - Mutation 2: the ack must echo the delivered nonce (and messageID + generation).

  func testAdapterRejectsAckWithWrongNonce() {
    let envelope = makeEnvelope()
    let deliveredNonce = UUID()
    let wrongNonce = UUID()
    // The recipient drops an ack echoing a DIFFERENT nonce — must not be accepted as this delivery.
    let ack = ObservedAck(
      record: AcknowledgementRecord(
        messageID: envelope.messageID, nonce: wrongNonce, recipientGeneration: 1),
      receivedAt: clock, ackAt: clock.addingTimeInterval(10))
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: ack)
    let adapter = ClaudeCrossSessionAdapter(transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: deliveredNonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    XCTAssertEqual(
      outcome, .acceptedNoAck(nonce: deliveredNonce),
      "an ack echoing the wrong nonce is not this delivery's ack")
  }

  func testAdapterAcknowledgesWhenAckEchoesNonceMessageIDAndGeneration() {
    let envelope = makeEnvelope(generation: 3)
    let nonce = UUID()
    let record = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 3)
    let ack = ObservedAck(
      record: record, receivedAt: clock, ackAt: clock.addingTimeInterval(10))
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: ack)
    let adapter = ClaudeCrossSessionAdapter(transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(generation: 3),
      deadline: deadline, now: { self.clock })

    XCTAssertEqual(
      outcome, .acknowledged(record, receivedAt: clock, ackAt: clock.addingTimeInterval(10)),
      "a valid ack echoing nonce + messageID + generation is an acknowledged delivery")
  }

  // MARK: - (A) Claude cross-session BUSY self-pair (O-8, O-9 queue-drain): requires a fresh DONE marker

  /// A busy cross-session leg acknowledges ONLY when the DONE marker proves the pinned task drained the
  /// queued message uncancelled AND the O-7 ack is valid. Both present → acknowledged.
  func testCrossSessionBusyLegAcknowledgesWithDoneMarkerAndValidAck() {
    let envelope = makeEnvelope(generation: 2)
    let nonce = UUID()
    let record = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 2)
    let ack = ObservedAck(record: record, receivedAt: clock, ackAt: clock.addingTimeInterval(10))
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: ack, doneMarkerObserved: true)
    let adapter = ClaudeCrossSessionAdapter(transport: transport, requiresDoneMarker: true)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(generation: 2),
      deadline: deadline, now: { self.clock })

    XCTAssertEqual(
      outcome, .acknowledged(record, receivedAt: clock, ackAt: clock.addingTimeInterval(10)),
      "a busy self-pair passes only with a fresh DONE marker AND a validated O-7 ack")
  }

  /// The anti-theater case: a busy leg WITHOUT the DONE marker is a RetryableFailure, NEVER acknowledged —
  /// even if a valid ack is present. A queued message that cancelled the recipient's task is not a busy pass
  /// (spec 393). Dropping the `requiresDoneMarker` guard (mutation xsession-busy-done) reds this: the leg
  /// would acknowledge on the ack alone, exactly the false pass the DONE marker guards against.
  func testCrossSessionBusyLegWithoutDoneMarkerIsRetryableEvenWithValidAck() {
    let envelope = makeEnvelope(generation: 2)
    let nonce = UUID()
    let record = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 2)
    let ack = ObservedAck(record: record, receivedAt: clock, ackAt: clock.addingTimeInterval(10))
    // Valid ack present, but the busy task's DONE marker never landed (task did not complete uncancelled).
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: ack, doneMarkerObserved: false)
    let adapter = ClaudeCrossSessionAdapter(
      transport: transport, requiresDoneMarker: true, doneMarkerPollInterval: 0.01)

    // deadline == the fixed clock: the bounded DONE poll trips its `now() >= deadline` bound on the FIRST
    // iteration and returns retryable FAST — it must never spin on a fixed clock (mirrors the prompt-boundary
    // no-DONE test). A future deadline with a fixed clock would hang the offline suite (caught 2026-08-22).
    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(generation: 2),
      deadline: clock, now: { self.clock })

    XCTAssertEqual(
      outcome,
      .retryableFailure(
        reason: "busy task DONE marker not observed — the active work did not complete uncancelled"),
      "a busy cell with no DONE marker is a retry, never an acknowledged delivery — even with a valid ack")
  }

  /// A busy leg whose transport is unavailable is blocked (O-2), never retried or acknowledged.
  func testCrossSessionBusyLegBlocksWhenTransportUnavailable() {
    let envelope = makeEnvelope()
    let transport = FakeRecipientTransport(
      acceptance: .unavailable(reason: "recipient never signaled a fresh SessionStart"), ack: nil)
    let adapter = ClaudeCrossSessionAdapter(transport: transport, requiresDoneMarker: true)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: UUID()), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    XCTAssertEqual(
      outcome, .blocked(reason: "recipient never signaled a fresh SessionStart"),
      "an unavailable transport is blocked (O-2), never a busy retry or acknowledgement")
  }

  // MARK: - Mutation 3: the document fallback is labeled degraded and NEVER a live delivery.

  func testDocumentFallbackAdapterNeverReportsLiveDelivery() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    // Even if a (spurious) ack is present, the document fallback is degraded by construction.
    let record = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)
    let ack = ObservedAck(record: record, receivedAt: clock, ackAt: clock)
    let transport = FakeRecipientTransport(acceptance: .accepted, ack: ack)
    let adapter = DocumentFallbackAdapter(transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .degraded = outcome else {
      return XCTFail("the document fallback must report degraded, never acknowledged (spec line 394)")
    }
    XCTAssertEqual(adapter.mechanism, .documentFallback)
  }

  // MARK: - Blocked, never failed: an unavailable transport is a blocked outcome (O-2).

  func testAdapterReportsBlockedWhenTransportUnavailable() {
    let envelope = makeEnvelope()
    let transport = FakeRecipientTransport(
      acceptance: .unavailable(reason: "CLI absent"), ack: nil)
    let adapter = ClaudeCrossSessionAdapter(transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: UUID()), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .blocked = outcome else {
      return XCTFail("an unavailable transport is blocked, never failed (O-2 three-valued verdict)")
    }
  }
}

// MARK: - Fake transport (offline; never spawns)

/// A fake `RecipientTransport` that answers `send` with a fixed acceptance and `pollAck` with a fixed
/// observed ack (or nil). It records every payload it was asked to send so a dropped guard is visible.
final class FakeRecipientTransport: RecipientTransport, @unchecked Sendable {
  private let acceptance: TransportAcceptance
  private let ack: ObservedAck?
  /// Models the recipient's busy-task DONE proof (spec 393). Default `true` (idle legs run no busy task);
  /// a busy test sets it `false` to model a task that never completed uncancelled.
  private let doneMarker: Bool
  private let lock = NSLock()
  private var sent: [DeliveryPayload] = []
  var sentPayloads: [DeliveryPayload] { lock.withLock { sent } }

  init(acceptance: TransportAcceptance, ack: ObservedAck?, doneMarkerObserved: Bool = true) {
    self.acceptance = acceptance
    self.ack = ack
    self.doneMarker = doneMarkerObserved
  }

  func send(_ payload: DeliveryPayload) -> TransportAcceptance {
    lock.withLock { sent.append(payload) }
    return acceptance
  }

  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? {
    ack
  }

  func doneMarkerObserved() -> Bool { doneMarker }
}
