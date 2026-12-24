import AgentStateCore
import Foundation

/// The automation steps one agent's arbiter serializes (A16).
public enum AutomationAction: String, Sendable, Equatable, CaseIterable {
  case rotation
  /// A usage move to another account (AP-8).
  case failover
  /// Codex's typed "continue" after a limit (after C0b only).
  case limitResume
  case delivery
  case deliverNow
}

/// One granted step. Hand it back with `release` when the step is over.
public struct AutomationLease: Sendable, Hashable {
  public let id: UUID
  public let action: AutomationAction
}

/// Why the arbiter said no. `description` is the hold reason a pane or message row shows.
public enum ArbiterRefusal: Sendable, Equatable, CustomStringConvertible {
  /// Another step holds the agent.
  case busy(AutomationAction)
  /// A rotation or failover runs and has not reached cutover.
  case rotationInProgress
  /// A rotation or failover is past cutover: no failover may start (A16).
  case rotationFinishing

  public var description: String {
    switch self {
    case .busy(.delivery), .busy(.deliverNow): "a message is being delivered"
    case .busy(.limitResume): "resuming after a usage limit"
    case .busy(.rotation), .busy(.failover), .rotationInProgress: "rotation in progress"
    case .rotationFinishing: "a rotation is finishing"
    }
  }
}

public enum ArbiterDecision: Sendable, Equatable {
  case granted(AutomationLease)
  case refused(ArbiterRefusal)
}

/// What `limitHit` did.
public enum LimitHitOutcome: Sendable, Equatable {
  case noRotation
  /// A rotation before its input lock was rolled back; the limit path (A1) may proceed.
  case rotationRolledBack
  /// A rotation is past its input lock and finishes.
  case rotationFinishing
}

/// One serializer per agent for rotation, failover, limit resume, delivery and Deliver Now (A16, I20).
/// Exactly one step holds an agent at a time:
///
/// - A rotation or failover holds from its first step after the safe point to the end of retirement;
///   a delivery or Deliver Now asked meanwhile is refused "rotation in progress" (it waits; the ledger
///   keeps it queued).
/// - A failover asked while a rotation is past cutover is refused (A16).
/// - A limit hit while a rotation is before its input lock (`requestingHandoff` … `awaitingReady`)
///   rolls the rotation back; `limitHit` returns once it has, so the limit path never overlaps it.
public actor AgentAutomationArbiter {
  public typealias Interrupt = @Sendable (RotationRollback) async -> Void

  private struct Holder {
    let lease: AutomationLease
    var phase: RotationPhase?
    let interrupt: Interrupt?
  }

  public let agent: AgentID
  private var holder: Holder?

  public init(agent: AgentID) {
    self.agent = agent
  }

  /// The step holding the agent now.
  public var current: AutomationAction? { holder?.lease.action }

  /// Grants `action` when nothing holds the agent. A rotation passes `interrupt`, which rolls it back
  /// and returns when it has.
  public func acquire(_ action: AutomationAction, interrupt: Interrupt? = nil) -> ArbiterDecision {
    if let holder {
      return .refused(refusal(for: action, against: holder))
    }
    let lease = AutomationLease(id: UUID(), action: action)
    holder = Holder(lease: lease, phase: nil, interrupt: interrupt)
    return .granted(lease)
  }

  /// Whether `lease` is the step holding the agent now. The injector (core-three I1b #3) writes only
  /// for the current holder: a released or stale lease is refused.
  public func holds(_ lease: AutomationLease) -> Bool {
    holder?.lease == lease
  }

  public func release(_ lease: AutomationLease) {
    guard holder?.lease == lease else { return }
    holder = nil
  }

  /// A rotation reports each phase, so the crossing rules know where it stands.
  public func noteRotationPhase(_ phase: RotationPhase, lease: AutomationLease) {
    guard holder?.lease == lease else { return }
    holder?.phase = phase
  }

  /// A usage limit hit this agent (A1). Rolls back a rotation that has not locked the predecessor's
  /// input yet, and returns after the rollback.
  public func limitHit() async -> LimitHitOutcome {
    guard let holder, holder.lease.action == .rotation || holder.lease.action == .failover else { return .noRotation }
    guard holder.phase?.rollsBackOnLimitHit ?? true else { return .rotationFinishing }
    await holder.interrupt?(.usageLimit)
    return .rotationRolledBack
  }

  private func refusal(for action: AutomationAction, against holder: Holder) -> ArbiterRefusal {
    let isRotation = holder.lease.action == .rotation || holder.lease.action == .failover
    guard isRotation else { return .busy(holder.lease.action) }
    if action == .failover, holder.phase?.isPastCutover == true { return .rotationFinishing }
    return .rotationInProgress
  }
}
