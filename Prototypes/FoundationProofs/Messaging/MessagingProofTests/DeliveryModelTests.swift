import MessagingPrototype
import XCTest

/// Sub-task 5a: the deterministic, provider-independent delivery state machine.
///
/// These tests pin the CommandOS delivery contract (spec line 387 + OR-6) BEFORE any provider is
/// involved. `AcceptedByTransport` is never success; `Acknowledged` requires a validated ack record
/// echoing the messageID and the per-delivery nonce; duplicate transport events fold into one logical
/// delivery; a generation mismatch can never awaken a rotated predecessor; a bounded-timeout expiry
/// maps to `RetryableFailure`, never `Refused`. Every behavioral guard carries a `// MUTATION POINT n:`
/// label in the production source and is proven by exactly one named test here.
final class DeliveryModelTests: XCTestCase {
  // Fixed, deterministic clock — no wall-clock reads, so every run is reproducible.
  private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
  private let t1 = Date(timeIntervalSince1970: 1_700_000_001)
  private let t2 = Date(timeIntervalSince1970: 1_700_000_002)
  private let t3 = Date(timeIntervalSince1970: 1_700_000_003)
  private let t4 = Date(timeIntervalSince1970: 1_700_000_004)
  private let t5 = Date(timeIntervalSince1970: 1_700_000_005)

  private func makeEnvelope(
    messageID: UUID = UUID(),
    idempotencyKey: UUID = UUID(),
    recipientGeneration: UInt64 = 1,
    expiresAt: Date? = nil
  ) -> MessageEnvelope {
    MessageEnvelope(
      messageID: messageID,
      projectID: UUID(),
      senderRole: "orchestrator",
      recipientRole: "executor",
      recipientGeneration: recipientGeneration,
      createdAt: t0,
      expiresAt: expiresAt,
      idempotencyKey: idempotencyKey,
      body: "COMMANDOS-MSG"
    )
  }

  /// Drives a fresh machine to `.received` for one delivery attempt with the given nonce, so a test
  /// can focus on the acknowledgement behavior. Returns the machine at `.received`.
  private func drivenToReceived(
    _ envelope: MessageEnvelope, nonce: UUID
  ) -> DeliveryStateMachine {
    var machine = DeliveryStateMachine(envelope: envelope)
    machine = machine.process(.route, at: t0).machine
    machine = machine.process(.transportAccepted(nonce: nonce), at: t1).machine
    machine = machine.process(.receiptObserved(nonce: nonce), at: t2).machine
    return machine
  }

  // MARK: - Fault 1 (spec 387): duplicate acknowledgement folds into one logical delivery.

  func testDuplicateAcknowledgementFoldsToOneLogicalDelivery() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let machine = drivenToReceived(envelope, nonce: nonce)
    let ack = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)

    let first = machine.process(.acknowledge(ack), at: t3)
    XCTAssertEqual(first.effects, [.acknowledgedDelivery(messageID: envelope.messageID)])
    XCTAssertEqual(first.machine.state, .acknowledged)
    XCTAssertTrue(first.machine.isLiveDelivered, "the first validated ack is a live delivery")

    // The SAME ack (same messageID + nonce) arrives again — a duplicate transport event.
    let second = first.machine.process(.acknowledge(ack), at: t3)
    XCTAssertEqual(second.effects, [], "a duplicate ack emits no second Acknowledged")
    XCTAssertEqual(second.machine.state, .acknowledged)
  }

  // MARK: - Fault 2 (spec 387): stale recipientGeneration is refused; predecessor never awakened.

  func testStaleRecipientGenerationIsRefusedAndNeverAwakensPredecessor() {
    let envelope = makeEnvelope(recipientGeneration: 1)
    let nonce = UUID()
    var machine = drivenToReceived(envelope, nonce: nonce)
    // The recipient rotated to a new generation after the envelope targeted generation 1.
    machine = machine.process(.recipientRotated(newGeneration: 2), at: t2).machine

    // The ack echoes the OLD generation the envelope targeted.
    let staleAck = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)
    let result = machine.process(.acknowledge(staleAck), at: t3)

    XCTAssertEqual(result.machine.state, .refused, "a stale generation is refused")
    XCTAssertEqual(result.effects, [], "the rotated predecessor is never awakened")
    XCTAssertFalse(result.machine.isLiveDelivered)
  }

  // MARK: - Fault 3 (spec 387): replay after expiry is Expired, never re-delivered.

  func testReplayAfterExpiryIsExpiredNeverRedelivered() {
    let envelope = makeEnvelope(expiresAt: t2)
    let nonce = UUID()
    let machine = drivenToReceived(envelope, nonce: nonce)
    let ack = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)

    // The ack (a replay) arrives AFTER expiresAt (t2 < t3).
    let result = machine.process(.acknowledge(ack), at: t3)

    XCTAssertEqual(result.machine.state, .expired, "an expired message is Expired")
    XCTAssertEqual(result.effects, [], "an expired message is never re-delivered")
    XCTAssertFalse(result.machine.isLiveDelivered)
  }

  // MARK: - Fault 4 (spec 387): delivery reported before acknowledgement is unrepresentable.

  func testTransportAcceptanceNeverReachesAcknowledgedWithoutAck() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    var machine = DeliveryStateMachine(envelope: envelope)

    machine = machine.process(.route, at: t0).machine
    let accepted = machine.process(.transportAccepted(nonce: nonce), at: t1)
    XCTAssertEqual(accepted.machine.state, .acceptedByTransport)
    XCTAssertEqual(accepted.effects, [], "transport acceptance emits no acknowledged delivery")
    XCTAssertFalse(accepted.machine.isLiveDelivered)

    // Even after an observed receipt, without a validated ack there is no Acknowledged.
    let received = accepted.machine.process(.receiptObserved(nonce: nonce), at: t2)
    XCTAssertEqual(received.machine.state, .received)
    XCTAssertEqual(received.effects, [])
    XCTAssertFalse(received.machine.isLiveDelivered)
  }

  // MARK: - Fault 5 (spec 387): recipient crash after receipt, before ack -> one logical delivery.

  func testRecipientCrashRedeliveryYieldsExactlyOneAcknowledgedDelivery() {
    // messageID and idempotencyKey are stable across redeliveries; the nonce is per-attempt.
    let envelope = makeEnvelope()
    let nonceA = UUID()
    let nonceB = UUID()

    // Attempt A: delivered and received, then the recipient crashes before acknowledging.
    var machine = drivenToReceived(envelope, nonce: nonceA)

    // Redelivery attempt B (same messageID/idempotencyKey, new nonce) after the recipient restarts.
    machine = machine.process(.transportAccepted(nonce: nonceB), at: t3).machine
    machine = machine.process(.receiptObserved(nonce: nonceB), at: t4).machine

    // The restarted recipient acknowledges BOTH delivery attempts.
    let ackB = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonceB, recipientGeneration: 1)
    let ackA = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonceA, recipientGeneration: 1)

    let deliveredB = machine.process(.acknowledge(ackB), at: t5)
    XCTAssertEqual(deliveredB.effects, [.acknowledgedDelivery(messageID: envelope.messageID)])

    let foldedA = deliveredB.machine.process(.acknowledge(ackA), at: t5)
    XCTAssertEqual(
      foldedA.effects, [], "a redelivery under the same message folds to one logical delivery")
    XCTAssertEqual(foldedA.machine.state, .acknowledged)
  }

  // MARK: - Fault 6 (OR-6 line 414): sender crash reloads the durable outbox, no re-issue.

  func testSenderCrashReloadsDurableOutboxWithoutReissuingMessageID() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    var outbox = DurableOutbox()

    // The sender routes the message; routing durably persists the envelope to the outbox.
    var machine = DeliveryStateMachine(envelope: envelope)
    let routed = machine.process(.route, at: t0)
    outbox.apply(routed.effects, envelope: envelope)
    machine = routed.machine
    machine = machine.process(.transportAccepted(nonce: nonce), at: t1).machine

    // SENDER CRASH after AcceptedByTransport, before ack. The in-memory machine is lost.
    // RESTART: the only durable record is the outbox. A missing record forces the sender to
    // re-issue a brand-new logical message (a fresh messageID) — which the assertions forbid.
    let resumeEnvelope =
      outbox.reload(messageID: envelope.messageID)
      ?? makeEnvelope(messageID: UUID(), idempotencyKey: UUID())
    XCTAssertEqual(
      resumeEnvelope.messageID, envelope.messageID,
      "sender restart reloads the SAME logical message, never re-issues a new messageID")
    XCTAssertEqual(resumeEnvelope.idempotencyKey, envelope.idempotencyKey)

    // The reloaded delivery drives to a single acknowledged delivery under the original messageID.
    // The resumed delivery is a NEW attempt, so it carries a FRESH nonce (nonce-per-attempt).
    let resumeNonce = UUID()
    var resumed = DeliveryStateMachine(envelope: resumeEnvelope)
    resumed = resumed.process(.route, at: t2).machine
    resumed = resumed.process(.transportAccepted(nonce: resumeNonce), at: t3).machine
    resumed = resumed.process(.receiptObserved(nonce: resumeNonce), at: t4).machine
    let ack = AcknowledgementRecord(
      messageID: resumeEnvelope.messageID, nonce: resumeNonce, recipientGeneration: 1)
    let done = resumed.process(.acknowledge(ack), at: t5)
    XCTAssertEqual(done.effects, [.acknowledgedDelivery(messageID: envelope.messageID)])
  }

  // MARK: - Additional: Held and Refused are never success.

  func testHeldAndRefusedAreNeverSuccess() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let base = drivenToReceived(envelope, nonce: nonce)

    let held = base.process(.inboxHeld, at: t3)
    XCTAssertEqual(held.machine.state, .held)
    XCTAssertEqual(held.effects, [])
    XCTAssertFalse(held.machine.isLiveDelivered, "Held is never a live delivery")

    let refused = base.process(.inboxRefused, at: t3)
    XCTAssertEqual(refused.machine.state, .refused)
    XCTAssertEqual(refused.effects, [])
    XCTAssertFalse(refused.machine.isLiveDelivered, "Refused is never a live delivery")
  }

  // MARK: - Additional: a bounded-timeout expiry maps to RetryableFailure, never Refused.

  func testBoundedTimeoutMapsToRetryableFailureNeverRefused() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let machine = drivenToReceived(envelope, nonce: nonce)

    let timedOut = machine.process(.timedOut, at: t3)
    XCTAssertEqual(
      timedOut.machine.state, .retryableFailure, "a bounded-timeout is an honest RetryableFailure")
    XCTAssertNotEqual(timedOut.machine.state, .refused, "a timeout is never a recipient Refused")
    XCTAssertEqual(timedOut.effects, [.scheduleRetry(messageID: envelope.messageID)])
  }

  // MARK: - Additional: a RetryableFailure retry preserves the idempotency fold.

  func testRetryableFailureRetryPreservesIdempotencyFold() {
    let envelope = makeEnvelope()
    let nonceA = UUID()
    let nonceB = UUID()

    // Attempt A times out into RetryableFailure.
    var machine = drivenToReceived(envelope, nonce: nonceA)
    machine = machine.process(.timedOut, at: t3).machine
    XCTAssertEqual(machine.state, .retryableFailure)

    // Retry re-routes the SAME logical message and delivers attempt B, which is acknowledged.
    machine = machine.process(.retry, at: t3).machine
    machine = machine.process(.transportAccepted(nonce: nonceB), at: t4).machine
    machine = machine.process(.receiptObserved(nonce: nonceB), at: t4).machine
    let ackB = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonceB, recipientGeneration: 1)
    let delivered = machine.process(.acknowledge(ackB), at: t5)
    XCTAssertEqual(delivered.effects, [.acknowledgedDelivery(messageID: envelope.messageID)])

    // A belated ack for the timed-out attempt A folds — no second logical delivery.
    let ackA = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonceA, recipientGeneration: 1)
    let folded = delivered.machine.process(.acknowledge(ackA), at: t5)
    XCTAssertEqual(folded.effects, [], "the retry preserves the idempotency fold")
  }

  // MARK: - Terminal states absorb every non-acknowledgement event (no resurrection).

  func testTerminalStatesAbsorbNonAcknowledgementEvents() {
    let envelope = makeEnvelope()
    let nonce = UUID()

    // A refused delivery must never be resurrected by a later timeout + retry, and it leaks no
    // effect (a mutant that absorbs the state but emits scheduleRetry must not survive).
    let refused = drivenToReceived(envelope, nonce: nonce).process(.inboxRefused, at: t3).machine
    XCTAssertEqual(refused.state, .refused)
    let afterTimeout = refused.process(.timedOut, at: t4)
    XCTAssertEqual(afterTimeout.machine.state, .refused, "a refused delivery absorbs timedOut")
    XCTAssertEqual(afterTimeout.effects, [], "a refused delivery leaks no scheduleRetry")
    let afterRetry = afterTimeout.machine.process(.retry, at: t4)
    XCTAssertEqual(afterRetry.machine.state, .refused, "a refused delivery is never resurrected by retry")
    XCTAssertEqual(afterRetry.effects, [])

    // Held and Expired likewise absorb further inbox and timeout events with no leaked effect.
    let held = drivenToReceived(envelope, nonce: nonce).process(.inboxHeld, at: t3).machine
    let heldThenRefused = held.process(.inboxRefused, at: t4)
    XCTAssertEqual(heldThenRefused.machine.state, .held, "held absorbs inboxRefused")
    XCTAssertEqual(heldThenRefused.effects, [])
    let heldThenTimeout = held.process(.timedOut, at: t4)
    XCTAssertEqual(heldThenTimeout.machine.state, .held, "held absorbs timedOut")
    XCTAssertEqual(heldThenTimeout.effects, [], "a held delivery leaks no scheduleRetry")

    let expiredEnvelope = makeEnvelope(expiresAt: t2)
    let expNonce = UUID()
    let ack = AcknowledgementRecord(
      messageID: expiredEnvelope.messageID, nonce: expNonce, recipientGeneration: 1)
    let expired = drivenToReceived(expiredEnvelope, nonce: expNonce)
      .process(.acknowledge(ack), at: t3).machine
    XCTAssertEqual(expired.state, .expired)
    let expiredThenTimeout = expired.process(.timedOut, at: t4)
    XCTAssertEqual(expiredThenTimeout.machine.state, .expired, "expired absorbs timedOut")
    XCTAssertEqual(expiredThenTimeout.effects, [])
  }

  // MARK: - A completed delivery is never demoted by a replayed acknowledgement.

  func testAcknowledgedDeliveryIsNotDemotedByReplayAfterExpiry() {
    let envelope = makeEnvelope(expiresAt: t4)
    let nonce = UUID()
    let ack = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)

    // Acknowledge BEFORE expiresAt.
    let acked = drivenToReceived(envelope, nonce: nonce).process(.acknowledge(ack), at: t3)
    XCTAssertEqual(acked.machine.state, .acknowledged)
    XCTAssertTrue(acked.machine.isLiveDelivered)

    // Replay the SAME ack AFTER expiresAt (t4 < t5). A completed delivery is never demoted.
    let replayed = acked.machine.process(.acknowledge(ack), at: t5)
    XCTAssertEqual(replayed.machine.state, .acknowledged, "a completed delivery is never demoted to Expired")
    XCTAssertEqual(replayed.effects, [])
    XCTAssertTrue(replayed.machine.isLiveDelivered)
  }

  func testAcknowledgedDeliveryIsNotDemotedByReplayEchoingBumpedGeneration() {
    let envelope = makeEnvelope(recipientGeneration: 1)
    let nonce = UUID()
    let ack = AcknowledgementRecord(messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1)

    let acked = drivenToReceived(envelope, nonce: nonce).process(.acknowledge(ack), at: t3)
    XCTAssertEqual(acked.machine.state, .acknowledged)

    // The recipient rotates AFTER acknowledgement; a terminal .acknowledged absorbs the rotation.
    let rotated = acked.machine.process(.recipientRotated(newGeneration: 2), at: t3).machine
    XCTAssertEqual(rotated.state, .acknowledged)

    // A replayed ack echoing the recipient's NEW generation folds — it never demotes to Refused.
    let bumpedAck = AcknowledgementRecord(
      messageID: envelope.messageID, nonce: nonce, recipientGeneration: 2)
    let replayed = rotated.process(.acknowledge(bumpedAck), at: t3)
    XCTAssertEqual(replayed.machine.state, .acknowledged, "a completed delivery is never demoted to Refused")
    XCTAssertEqual(replayed.effects, [])
    XCTAssertTrue(replayed.machine.isLiveDelivered)
  }

  // MARK: - A timeout before routing cannot strand an unpersisted message.

  func testTimeoutBeforeRoutingCannotStrandAnUnpersistedMessage() {
    let envelope = makeEnvelope()
    var outbox = DurableOutbox()

    // A brand-new queued delivery times out BEFORE it was ever routed, so no persistOutbox has run.
    let machine = DeliveryStateMachine(envelope: envelope)
    let timedOut = machine.process(.timedOut, at: t1)
    outbox.apply(timedOut.effects, envelope: envelope)

    // A timeout must not advance an unpersisted message into a retry/routing pipeline that a sender
    // crash would then lose. It stays queued, and the outbox never held it.
    XCTAssertEqual(
      timedOut.machine.state, .queued,
      "a timeout before routing does not strand an unpersisted message")
    XCTAssertEqual(timedOut.effects, [], "an unrouted timeout leaks no scheduleRetry")
    let retried = timedOut.machine.process(.retry, at: t2)
    XCTAssertEqual(retried.machine.state, .queued, "no retry pipeline exists for an unrouted message")
    XCTAssertEqual(retried.effects, [])
    XCTAssertNil(outbox.reload(messageID: envelope.messageID))
  }
}
