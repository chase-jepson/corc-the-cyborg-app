import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging
import SessionRotation

/// What the delivery loop needs from the App (core-three F2 #2): its shown agent panes, each agent's one
/// arbiter (A16) and its one injector (`PaneInjector`, I1b #3).
public protocol MessageDeliveryPanes: Sendable {
  /// The shown pane that runs `agent`'s active generation now, with its verdict for a write of `kind`;
  /// nil while none does. Never a staged hidden successor (review-i1c N-C).
  func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient?
  func arbiter(for agent: AgentID) async -> AgentAutomationArbiter
  /// Types `write` into `pane` for the step holding `lease`, only while `pane` still runs `agent`.
  func write(
    _ write: AutomationWrite, into pane: UUID, of agent: AgentRef, lease: AutomationLease,
    writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome
}

/// What one step of a recipient's loop did.
public enum MessageStepResult: Sendable, Equatable {
  case step(DeliveryOutcome)
  /// A step for this recipient is already running.
  case alreadyRunning
  /// The ledger refused or failed (read-only, I/O): nothing was typed.
  case problem(String)
}

/// One project's delivery loop (plan §3.9, F2 #2–#3): one step at a time per recipient, each through the
/// recipient's arbiter. A step plans first, so a waiting message never takes the arbiter; then, holding
/// the lease, SessionMessaging's `DeliveryDriver` writes the typing record, types the attempt through the
/// App's injector, and records what came of it. Delivered only on the recipient's own record (A11, fed
/// to the ledger by the App's signals observer); the Enter sent with no record in the window → not
/// confirmed (the breaker, §3.4).
public actor MessageDeliveryLoop {
  /// After a write the injector saw recorded, how long the recipient's record may take to reach the
  /// ledger before the message counts as not confirmed.
  public static let confirmationGrace: TimeInterval = 10

  public let ledger: MessageLedger
  private let panes: any MessageDeliveryPanes
  private let now: @Sendable () -> Date
  private let sleep: @Sendable (TimeInterval) async throws -> Void
  private let grace: TimeInterval
  private var stepping: Set<AgentID> = []
  /// The messages typed this run because Corc let go of its doubt about a Codex sub-agent (`CodexSubAgentDoubt`): their rows say so. Deliver Now's own click isn't one. A restart forgets them.
  public private(set) var wentOnAfterQuiet: Set<UUID> = []

  public init(
    ledger: MessageLedger, panes: any MessageDeliveryPanes, now: @escaping @Sendable () -> Date = Date.init,
    grace: TimeInterval = confirmationGrace,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
  ) {
    self.ledger = ledger
    self.panes = panes
    self.now = now
    self.grace = grace
    self.sleep = sleep
  }

  /// One step for `recipient`. `deliverNow`: the message Chase picked (PF9) — the write kind that
  /// overrides only the typing rule, Corc's own text in the box, an open breaker, and the loop guard's hold. `confirmed`: the
  /// confirm lines Chase accepted at the click (`DeliverNowCheck`); one that turns true after the click
  /// refuses the write, nothing typed (B13).
  public func step(_ recipient: AgentID, deliverNow: UUID? = nil, confirmed: [String] = []) async -> MessageStepResult {
    guard stepping.insert(recipient).inserted else { return .alreadyRunning }
    defer { stepping.remove(recipient) }
    let kind: WriteKind = deliverNow == nil ? .message : .deliverNow
    let found = await panes.recipient(recipient, kind: kind)
    let status = found?.status ?? MessageReadiness.notRunning(recipient)
    let (state, limits) = (await ledger.snapshot, await ledger.limits)
    let planned = DeliveryPlanner.next(for: status, in: state, now: now(), limits: limits, deliverNow: deliverNow)
    let attempt: MessageAttempt
    switch planned {
    case .idle: return .step(.idle)
    case .inFlight(let message): return .step(.inFlight(message))
    case .wait(let message, let hold): return .step(.waiting(message, hold))
    case .type(let next): attempt = next
    }
    guard let found else { return .step(.idle) }
    let arbiter = await panes.arbiter(for: recipient)
    let lease: AutomationLease
    switch await arbiter.acquire(deliverNow == nil ? .delivery : .deliverNow) {
    case .granted(let granted): lease = granted
    case .refused(let refusal):
      guard let message = await ledger.state(of: attempt.messageID) else { return .step(.idle) }
      return .step(.waiting(message, Self.hold(for: refusal)))
    }
    let result = await drive(
      recipient, pane: found.pane, lease: lease, kind: kind, deliverNow: deliverNow, confirmed: confirmed)
    await arbiter.release(lease)
    if case .step(.typed(let typed)) = result {
      watchConfirmation(of: typed)
      if deliverNow == nil, found.isSubAgentDoubtLetGo { wentOnAfterQuiet.insert(typed.messageID) }
    }
    return result
  }

  private func drive(
    _ recipient: AgentID, pane: UUID, lease: AutomationLease, kind: WriteKind, deliverNow: UUID?, confirmed: [String]
  ) async -> MessageStepResult {
    let panes = panes
    let injector = LeasedMessageInjector(
      ledger: ledger, panes: panes, pane: pane, lease: lease, confirmed: deliverNow == nil ? nil : confirmed, now: now)
    let driver = DeliveryDriver(
      ledger: ledger, injector: injector,
      status: { agent in await panes.recipient(agent, kind: kind)?.status ?? MessageReadiness.notRunning(agent) },
      now: now)
    do {
      return .step(try await driver.step(recipient, deliverNow: deliverNow))
    } catch {
      return .problem(Self.describe(error))
    }
  }

  /// The injector saw the prompt recorded, but the ledger hears of it from the App's signals observer: a
  /// record that never reaches it within `grace` leaves the message not confirmed, never delivered.
  private func watchConfirmation(of attempt: MessageAttempt) {
    let (ledger, grace, sleep, now) = (ledger, grace, sleep, now)
    Task {
      try? await sleep(grace)
      guard let message = await ledger.state(of: attempt.messageID), message.state == .typing,
        message.lastAttempt?.bodyNonce == attempt.bodyNonce
      else { return }
      try? await ledger.markUnconfirmed(attempt.messageID, now: now())
    }
  }

  static func hold(for refusal: ArbiterRefusal) -> DeliveryHold {
    switch refusal {
    case .busy(.rotation), .busy(.failover), .rotationInProgress, .rotationFinishing: .rotationInProgress
    case .busy(.limitResume): .usageLimit
    case .busy(.delivery), .busy(.deliverNow): .other(refusal.description)
    }
  }

  /// A ledger error in plain words, for Chase or an agent.
  public static func describe(_ error: any Error) -> String {
    if MessagingText.isReadOnly(error) { return MessagingText.readOnly }
    return switch error {
    case let problem as LedgerProblem: problem.description
    case let refusal as DeliveryRefusal: refusal.description
    default: "Corc couldn't update its messages (\(error))."
    }
  }
}

/// SessionMessaging's injector seam over the App's: composes the attempt (`MessageWrite`), types it for
/// the lease holder, and maps the outcome (`MessageWrite.injectionResult`). An Enter that went in with no
/// record in the injector's window marks the message not confirmed here, before the driver records the
/// outcome — "submitted" then changes nothing, and a late record still makes it delivered.
struct LeasedMessageInjector: MessageInjecting {
  let ledger: MessageLedger
  let panes: any MessageDeliveryPanes
  let pane: UUID
  let lease: AutomationLease
  /// Deliver Now's accepted confirm lines; nil for a plain delivery.
  let confirmed: [String]?
  let now: @Sendable () -> Date

  func inject(_ attempt: MessageAttempt) async throws -> InjectionResult {
    let write: AutomationWrite
    switch MessageWrite.make(for: attempt, deliverNow: confirmed != nil) {
    case .success(let made): write = made
    case .failure(let problem): return .notWritten(problem.description)
    }
    if let confirmed, let changed = await changedSinceTheClick(attempt.recipient.agentID, confirmed: confirmed) {
      return .notWritten(changed)
    }
    let outcome = await panes.write(
      write, into: pane, of: attempt.recipient, lease: lease,
      writeAhead: AttemptWriteAhead(ledger: ledger, attempt: attempt))
    if case .uncertain(_, enterSent: true, _) = outcome {
      try? await ledger.markUnconfirmed(attempt.messageID, now: now())
    }
    return MessageWrite.injectionResult(of: outcome)
  }

  /// Deliver Now, right before it types: a confirm line Chase did not accept at the click (a draft typed
  /// since, a breaker opened or Corc's own text left in the box since) refuses it, with the reason (B13).
  private func changedSinceTheClick(_ agent: AgentID, confirmed: [String]) async -> String? {
    let plain = await panes.recipient(agent, kind: .message)?.holds ?? []
    guard case .confirm(let lines) = DeliverNowCheck.of(deliverNowHolds: [], messageHolds: plain) else { return nil }
    let unconfirmed = lines.filter { !confirmed.contains($0) }
    return unconfirmed.isEmpty ? nil : MessagingText.changedSinceTheClick(unconfirmed)
  }
}

/// The injector's write-ahead for one attempt. The driver already wrote the ledger's typing record (with
/// the body nonce) before it called the injector, and records the outcome after; this only refuses the
/// first byte when the attempt stopped being the one in flight meanwhile — a cutover marked it rotated,
/// or Chase cancelled it — so nothing stale reaches the pane.
struct AttemptWriteAhead: AutomationWriteAhead {
  let ledger: MessageLedger
  let attempt: MessageAttempt

  func typing(_ write: AutomationWrite) async throws {
    guard let message = await ledger.state(of: attempt.messageID), message.state == .typing,
      message.lastAttempt?.bodyNonce == attempt.bodyNonce, message.lastAttempt?.recipient == attempt.recipient
    else { throw AttemptNotInFlight() }
  }

  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}

struct AttemptNotInFlight: Error, CustomStringConvertible {
  var description: String { "The message is no longer being typed." }
}
