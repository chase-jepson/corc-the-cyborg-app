import AgentStateCore
import Foundation

/// Types one attempt into its recipient's pane: the preface paste, the body paste, then the guarded
/// Enter (§3.5). The App's `PaneInjector` is the one conformer; it re-checks the verdict under its write
/// lock and writes into the stamped generation's pane only.
///
/// Contract: return `.notWritten` only when no byte was written; once one was, return `.submitted` or
/// `.enterWithheld`. Throwing means the outcome is unknown (bytes may have gone in): the message turns
/// not confirmed (`interrupted`) and is searched for before any re-type.
public protocol MessageInjecting: Sendable {
  func inject(_ attempt: MessageAttempt) async throws -> InjectionResult
}

/// What one delivery step did.
public enum DeliveryOutcome: Sendable, Equatable {
  case idle
  case inFlight(LedgerMessage)
  case waiting(LedgerMessage, DeliveryHold)
  /// Typed and submitted: delivered once the recipient records the prompt (`MessageLedger.record`), not
  /// confirmed if the window closes first (`markUnconfirmed`).
  case typed(MessageAttempt)
  /// Nothing reached the pane: the message waits again.
  case notWritten(MessageAttempt, String)
  /// The injector threw: the outcome is unknown, so the message is not confirmed and never typed again
  /// before a search.
  case interrupted(MessageAttempt, String)
  /// The pastes went in, the Enter did not: not confirmed.
  case enterWithheld(MessageAttempt, String)
  /// The recipient's generation changed between the plan and the write: nothing was typed, and the next
  /// step stamps the new one (I3).
  case restamp(MessageAttempt)
}

/// One step of a recipient's delivery loop (plan §3.9): plan, write the typing record, type, record the
/// outcome — in that order. The record comes first, so a crash mid-type reads as "maybe typed"; the
/// outcome comes after, so a hop that wrote nothing leaves the message waiting, never delivered (R3,
/// I11), and a hop that threw leaves it not confirmed, never typed twice.
///
/// The App's messaging service (F2) runs it through the recipient's automation arbiter (A16), feeds the
/// recipient's records to `MessageLedger.record`, and closes the confirmation window with
/// `markUnconfirmed`.
public struct DeliveryDriver: Sendable {
  public let ledger: MessageLedger
  public let injector: any MessageInjecting
  /// The recipient's status now. Asked again right before the typing record, so an attempt stamped with
  /// a generation that is no longer active is refused (I3).
  public let status: @Sendable (AgentID) async -> RecipientStatus?
  public let now: @Sendable () -> Date

  public init(
    ledger: MessageLedger, injector: any MessageInjecting,
    status: @escaping @Sendable (AgentID) async -> RecipientStatus?, now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.ledger = ledger
    self.injector = injector
    self.status = status
    self.now = now
  }

  /// One step for `recipient`. `deliverNow` is the message Chase picked with Deliver Now (its status
  /// then carries the overridden verdict).
  public func step(_ recipient: AgentID, deliverNow: UUID? = nil) async throws -> DeliveryOutcome {
    guard let planned = await status(recipient) else { return .idle }
    let state = await ledger.snapshot
    let step = DeliveryPlanner.next(
      for: planned, in: state, now: now(), limits: ledger.limits, deliverNow: deliverNow)
    let attempt: MessageAttempt
    switch step {
    case .idle: return .idle
    case .inFlight(let message): return .inFlight(message)
    case .wait(let message, let hold): return .waiting(message, hold)
    case .type(let planned): attempt = planned
    }
    do {
      let active = await status(recipient)?.activeGeneration
      try await ledger.beginTyping(attempt, activeGeneration: active, now: now())
    } catch DeliveryRefusal.staleGeneration {
      return .restamp(attempt)
    }
    let result: InjectionResult
    do {
      result = try await injector.inject(attempt)
    } catch {
      try await ledger.typingInterrupted(attempt, now: now())
      return .interrupted(attempt, String(describing: error))
    }
    try await ledger.finishTyping(attempt, result: result, now: now())
    switch result {
    case .submitted: return .typed(attempt)
    case .enterWithheld(let reason, _, _): return .enterWithheld(attempt, reason)
    case .notWritten(let reason): return .notWritten(attempt, reason)
    }
  }
}
