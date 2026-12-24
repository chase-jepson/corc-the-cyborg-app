import Foundation

/// Observes the current safe boundary for a target session (A1-2 ladder). The REAL conformer (unit K)
/// reads the hook drop file + PTY quiescence + process table and runs the `SafeBoundaryDetector`; the
/// offline tests inject a fake that returns scripted detections.
public protocol SafeBoundaryObserver: Sendable {
  func currentBoundary(now: Date) -> BoundaryDetection
}

/// The prompt-boundary injection transport. The REAL conformer (unit K) injects into the Session-Host
/// PTY with herdr bracketed-paste honesty + delayed Enter (O-3); the offline tests inject a fake.
public protocol PromptBoundaryTransport: Sendable {
  /// Inject the payload at the current moment. `atSafeBoundary` records the adapter's decision so a fake
  /// busy recipient can model interruption when injected mid-turn (no DONE marker).
  func inject(_ payload: DeliveryPayload, atSafeBoundary: Bool) -> TransportAcceptance
  /// Poll the O-7 ack drop for this logical message until `deadline`.
  func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck?
  /// Whether the recipient's active task completed UNCANCELLED (spec line 393 DONE marker). A busy leg
  /// passes only if the DONE marker is present — proof the injection did not interrupt the work.
  func doneMarkerObserved() -> Bool
}

/// Claude cross-home and cross-provider directions: `safePointPromptInjection` over the Session-Host PTY
/// (O-3). The adapter injects ONLY at a confirmed idle safe boundary (A1-2). For a busy recipient it
/// HOLDS and delivers at the next observed boundary (O-9); a busy pass additionally requires the DONE
/// marker (spec line 393).
public struct ClaudePromptBoundaryAdapter: RecipientAdapter {
  public let mechanism: DeliveryMechanism = .safePointPromptInjection
  private let observer: SafeBoundaryObserver
  private let transport: PromptBoundaryTransport
  /// Busy legs require the DONE marker; idle legs do not run a busy task, so they do not.
  private let requiresDoneMarker: Bool
  /// How often the busy leg re-checks the DONE marker while polling for it (bounded by the ack deadline).
  private let doneMarkerPollInterval: TimeInterval
  /// How often a busy leg re-checks for the recipient's next idle safe boundary while HOLDING (O-9),
  /// bounded by the ack deadline.
  private let boundaryPollInterval: TimeInterval

  public init(
    observer: SafeBoundaryObserver, transport: PromptBoundaryTransport,
    requiresDoneMarker: Bool = false, doneMarkerPollInterval: TimeInterval = 0.5,
    boundaryPollInterval: TimeInterval = 0.5
  ) {
    self.observer = observer
    self.transport = transport
    self.requiresDoneMarker = requiresDoneMarker
    self.doneMarkerPollInterval = doneMarkerPollInterval
    self.boundaryPollInterval = boundaryPollInterval
  }

  public func deliver(
    _ payload: DeliveryPayload, to target: TargetSessionDescriptor,
    deadline: Date, now: @escaping () -> Date
  ) -> AdapterOutcome {
    // A busy leg (O-9 hold-then-deliver) HOLDS and POLLS for the recipient's next idle boundary — the
    // pinned task must complete and drain before injection. An idle leg checks once (it is idle-at-launch).
    // The busy poll is bounded by `deadline` — never hangs. Mirrors the awaitDoneMarker pattern.
    let boundary =
      requiresDoneMarker ? awaitIdleBoundary(until: deadline, now: now) : observer.currentBoundary(now: now())
    switch boundary.layer {
    case .none:
      return .blocked(reason: "no recipient process")
    case .processBackstop:
      // Layer 3 can never confirm a safe idle boundary — inject-at-backstop would be a blind write.
      return .degraded(reason: "process backstop only, no confirmed safe boundary: \(boundary.note)")
    case .hookPrimary, .ptyFallback:
      break
    }
    // MUTATION POINT (5c-4): inject ONLY at a confirmed idle boundary. Dropping this guard injects
    // during an active turn — the herdr Enter interrupts the work, the DONE marker never lands, and the
    // busy leg silently corrupts the recipient's task. A busy recipient must HOLD (O-9).
    guard boundary.atIdleBoundary else {
      return .held(reason: "no idle boundary yet (\(boundary.layer.rawValue)): \(boundary.note)")
    }
    switch transport.inject(payload, atSafeBoundary: true) {
    case .unavailable(let reason):
      return .blocked(reason: reason)
    case .accepted:
      break
    }
    // MUTATION POINT (5c-4 prompt-busy): a busy leg passes ONLY if the DONE marker proves the active work
    // completed UNCANCELLED. The marker is POLLED to `deadline` (mirrors the codex-busy 2026-08-22 fix):
    // the recipient writes it as the FINAL step SECONDS AFTER the injection, so a one-shot check races the
    // recipient and blocks every busy cell. Bounded by `deadline` (the same ack deadline) — never hangs.
    if requiresDoneMarker && !awaitDoneMarker(until: deadline, now: now) {
      return .retryableFailure(
        reason: "busy task DONE marker not observed — the active work did not complete uncancelled")
    }
    guard let ack = transport.pollAck(messageID: payload.envelope.messageID, deadline: deadline, now: now)
    else {
      return .acceptedNoAck(nonce: payload.nonce)
    }
    guard
      AckValidation.isValid(
        ack, forNonce: payload.nonce, messageID: payload.envelope.messageID,
        generation: target.recipientGeneration)
    else {
      return .acceptedNoAck(nonce: payload.nonce)
    }
    return .acknowledged(ack.record, receivedAt: ack.receivedAt, ackAt: ack.ackAt)
  }

  /// Poll the transport's DONE marker until observed or `deadline` passes (mirrors pollAck's bound and the
  /// codex-busy adapter). The busy task writes the marker as its FINAL step, seconds after the injection,
  /// so the observation must WAIT for it — a single check races the recipient. Bounded: it never hangs.
  private func awaitDoneMarker(until deadline: Date, now: () -> Date) -> Bool {
    while true {
      if transport.doneMarkerObserved() { return true }
      if now() >= deadline { return false }
      Thread.sleep(forTimeInterval: doneMarkerPollInterval)
    }
  }

  /// Poll for the recipient's next IDLE safe boundary while HOLDING a busy delivery (O-9). The pinned task
  /// is in flight when delivery starts, so the first observation is NOT idle; the adapter waits for the
  /// task to finish and drain (its Stop hook + post-Stop quiet window). Bounded by `deadline` — never
  /// hangs. Returns as soon as an idle boundary is observed, or the latest detection at the deadline (the
  /// caller then HOLDS → blocked). A terminal layer (no process, or backstop-only — no confirmable safe
  /// boundary) returns immediately: waiting cannot turn it into an idle boundary.
  private func awaitIdleBoundary(until deadline: Date, now: @escaping () -> Date) -> BoundaryDetection {
    var latest = observer.currentBoundary(now: now())
    while !latest.atIdleBoundary {
      // MUTATION POINT (5c-4d busy-hold-poll): a busy leg must WAIT for the post-task idle boundary, not
      // one-shot .held. Dropping the wait (returning the first, in-task detection) blocks every busy cell
      // whose task is still running at delivery time — the recipient is busy BY CONSTRUCTION (O-9).
      if latest.layer == .none || latest.layer == .processBackstop { return latest }
      if now() >= deadline { return latest }
      Thread.sleep(forTimeInterval: boundaryPollInterval)
      latest = observer.currentBoundary(now: now())
    }
    return latest
  }
}
