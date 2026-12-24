import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the prompt-boundary adapter drives the A1-2 ladder + herdr injection. It
/// injects ONLY at a confirmed idle boundary; a busy recipient holds (O-9) and a busy pass requires the
/// DONE marker (spec line 393). All against fakes — no PTY, no session, no provider usage.
final class ClaudePromptBoundaryAdapterTests: XCTestCase {
  private func makeEnvelope() -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "orchestrator",
      recipientRole: "executor", recipientGeneration: 1,
      createdAt: Date(timeIntervalSince1970: 1000), expiresAt: nil,
      idempotencyKey: UUID(), body: "COMMANDOS-MSG: hello")
  }
  private func makeTarget() -> TargetSessionDescriptor {
    TargetSessionDescriptor(recipientRole: "executor", recipientGeneration: 1, homeLabel: "claude-work")
  }
  private let clock = Date(timeIntervalSince1970: 2000)
  private var deadline: Date { clock.addingTimeInterval(30) }

  private func validAck(_ envelope: MessageEnvelope, nonce: UUID) -> ObservedAck {
    ObservedAck(
      record: AcknowledgementRecord(messageID: envelope.messageID, nonce: nonce, recipientGeneration: 1),
      receivedAt: clock, ackAt: clock.addingTimeInterval(10))
  }

  private func boundary(_ layer: BoundaryLayer, idle: Bool) -> FakeBoundaryObserver {
    FakeBoundaryObserver(detection: BoundaryDetection(layer: layer, atIdleBoundary: idle, note: "test"))
  }

  // MARK: - Mutation 4: a busy recipient (no idle boundary) HOLDS — never inject mid-turn.

  func testBusyDeliveryHoldsWhenNotAtIdleBoundary() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let observer = boundary(.hookPrimary, idle: false)  // active turn in flight, never becomes idle
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: false)
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: true)

    // Deadline already reached (== now): the busy hold-poll checks once, still sees an active turn, and
    // returns at the deadline → HELD (never injects mid-turn). Never hangs on the fixed clock.
    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: clock, now: { self.clock })

    guard case .held = outcome else {
      return XCTFail("a busy recipient with no idle boundary must HOLD, never be injected mid-turn")
    }
    XCTAssertEqual(transport.injectCount, 0, "holding must not inject — no interruption of the active turn")
  }

  // MARK: - Busy pass: at the idle boundary WITH the DONE marker → acknowledged.

  func testBusyDeliveryAcknowledgesAtBoundaryWithDoneMarker() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let observer = boundary(.hookPrimary, idle: true)  // post-Stop quiet elapsed
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: true)
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: true)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else {
      return XCTFail("at the boundary with the DONE marker the busy leg acknowledges")
    }
    XCTAssertEqual(transport.injectCount, 1)
  }

  // MARK: - Busy without a DONE marker (work was cancelled) → typed retry, never a pass.

  func testBusyDeliveryWithoutDoneMarkerIsRetryable() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let observer = boundary(.hookPrimary, idle: true)
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: false)
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: true)

    // Deadline already reached (== now): the bounded DONE poll checks once, sees no marker, and returns
    // false at the deadline (never hangs). A DONE that never appears is a typed retry, never a pass.
    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: clock, now: { self.clock })

    guard case .retryableFailure = outcome else {
      return XCTFail("no DONE marker means the active work did not complete uncancelled — not a pass")
    }
  }

  // MARK: - Busy DONE marker appears seconds AFTER injection → the bounded poll WAITS for it.

  func testBusyDeliveryWaitsForDoneMarkerToAppearAfterInjection() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let observer = boundary(.hookPrimary, idle: true)
    // The recipient writes the DONE marker only after several checks (as it finishes its steps). A
    // one-shot check right after injection would race it; the bounded poll must wait.
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: true,
      doneMarkerAfterCalls: 2)
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: true,
      doneMarkerPollInterval: 0.01)

    // Fixed clock stays below the deadline; the loop terminates when the marker appears (call 3), NOT by
    // the deadline — proving the adapter WAITED rather than one-shot-checking.
    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else {
      return XCTFail("the busy leg must WAIT for the DONE marker that lands after injection, not race it")
    }
    XCTAssertGreaterThan(transport.doneCalls, 1, "a one-shot check would not have waited — the poll must loop")
  }

  // MARK: - Busy HOLD-then-deliver (O-9): the recipient is busy at delivery; the adapter WAITS for idle.

  func testBusyDeliveryHoldsThenDeliversAtNextIdleBoundary() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    // Busy (active turn) for the first 2 checks — the pinned task is in flight — then idle (task drained).
    let observer = FakeBoundaryObserver(
      detection: BoundaryDetection(layer: .hookPrimary, atIdleBoundary: true, note: "post-task idle"),
      busyDetection: BoundaryDetection(layer: .hookPrimary, atIdleBoundary: false, note: "active turn"),
      idleAfterCalls: 2)
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: true)
    let adapter = ClaudePromptBoundaryAdapter(
      observer: observer, transport: transport, requiresDoneMarker: true,
      doneMarkerPollInterval: 0.01, boundaryPollInterval: 0.01)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else {
      return XCTFail("O-9: a busy recipient must HOLD, then deliver at the next idle boundary — not blocked")
    }
    XCTAssertEqual(transport.injectCount, 1, "inject exactly once, AT the idle boundary (never mid-turn)")
    XCTAssertGreaterThan(observer.calls, 1, "a one-shot boundary check would not have waited for idle")
  }

  // MARK: - Idle leg: acknowledged at the hook boundary (no busy task, no DONE requirement).

  func testIdleDeliveryAcknowledgesAtHookBoundary() {
    let envelope = makeEnvelope()
    let nonce = UUID()
    let observer = boundary(.hookPrimary, idle: true)
    let transport = FakePromptBoundaryTransport(
      acceptance: .accepted, ack: validAck(envelope, nonce: nonce), doneMarker: false)
    let adapter = ClaudePromptBoundaryAdapter(observer: observer, transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: nonce), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .acknowledged = outcome else { return XCTFail("idle boundary delivery acknowledges") }
    XCTAssertEqual(adapter.mechanism, .safePointPromptInjection)
  }

  // MARK: - Backstop-only detection is degraded, never a blind delivery.

  func testProcessBackstopDetectionIsDegradedNotDelivered() {
    let envelope = makeEnvelope()
    let observer = boundary(.processBackstop, idle: false)
    let transport = FakePromptBoundaryTransport(acceptance: .accepted, ack: nil, doneMarker: false)
    let adapter = ClaudePromptBoundaryAdapter(observer: observer, transport: transport)

    let outcome = adapter.deliver(
      DeliveryPayload(envelope: envelope, nonce: UUID()), to: makeTarget(),
      deadline: deadline, now: { self.clock })

    guard case .degraded = outcome else {
      return XCTFail("a process-backstop-only detection is degraded, never a blind injection")
    }
    XCTAssertEqual(transport.injectCount, 0)
  }
}

// MARK: - Fakes (offline; never touch a PTY)

final class FakeBoundaryObserver: SafeBoundaryObserver, @unchecked Sendable {
  private let detection: BoundaryDetection
  /// When set, the observer returns `busyDetection` for the first `idleAfterCalls` checks, then
  /// `detection` — models a busy task finishing so the boundary becomes idle only after the hold poll.
  private let busyDetection: BoundaryDetection?
  private let idleAfterCalls: Int
  private let lock = NSLock()
  private var _calls = 0
  var calls: Int { lock.withLock { _calls } }

  init(detection: BoundaryDetection, busyDetection: BoundaryDetection? = nil, idleAfterCalls: Int = 0) {
    self.detection = detection
    self.busyDetection = busyDetection
    self.idleAfterCalls = idleAfterCalls
  }

  func currentBoundary(now: Date) -> BoundaryDetection {
    lock.withLock {
      _calls += 1
      if let busyDetection, _calls <= idleAfterCalls { return busyDetection }
      return detection
    }
  }
}

final class FakePromptBoundaryTransport: PromptBoundaryTransport, @unchecked Sendable {
  private let acceptance: TransportAcceptance
  private let ack: ObservedAck?
  private let doneMarker: Bool
  /// The DONE marker becomes observable only AFTER this many `doneMarkerObserved()` calls — models the
  /// busy task writing its marker seconds after injection (0 = observable on the first check).
  private let doneMarkerAfterCalls: Int
  private let lock = NSLock()
  private var _injectCount = 0
  private var _doneCalls = 0
  var injectCount: Int { lock.withLock { _injectCount } }
  var doneCalls: Int { lock.withLock { _doneCalls } }

  init(
    acceptance: TransportAcceptance, ack: ObservedAck?, doneMarker: Bool,
    doneMarkerAfterCalls: Int = 0
  ) {
    self.acceptance = acceptance
    self.ack = ack
    self.doneMarker = doneMarker
    self.doneMarkerAfterCalls = doneMarkerAfterCalls
  }

  func inject(_ payload: DeliveryPayload, atSafeBoundary: Bool) -> TransportAcceptance {
    lock.withLock { _injectCount += 1 }
    return acceptance
  }
  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? { ack }
  func doneMarkerObserved() -> Bool {
    lock.withLock { _doneCalls += 1; return doneMarker && _doneCalls > doneMarkerAfterCalls }
  }
}
