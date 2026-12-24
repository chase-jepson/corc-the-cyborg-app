import Foundation

/// Who started an agent pane's latest turn (core-three plan §4 "Waiting alerts", PF11).
public enum AgentTurnOrigin: Sendable, Equatable {
  /// Chase typed it, or Corc can't tell: the waiting alert works as it always did.
  case owner
  /// Corc typed a message from another agent into the pane (F2).
  case message
  /// Corc started it for a rotation: the handoff request or a successor's kickoff (F3). "Continue"
  /// starts real work, so it is no rotation turn (corc4's ruling, Q2).
  case rotation
}

/// PF11 (provisional, pending Chase): a turn Corc started for a rotation raises no "waiting on you"
/// alert when it ends — nobody asked Chase anything. A turn a message started alerts as today: the
/// agent may now wait on him.
public enum AutomationTurnRule {
  public static func raisesWaitingAlert(_ origin: AgentTurnOrigin) -> Bool {
    switch origin {
    case .owner, .message: true
    case .rotation: false
    }
  }
}

/// Who started each agent pane's latest turn, and which turn ENDS are no news to Chase (PF11; corc4's
/// ruling on review-i1a MED-7, the safe reading until Chase confirms): only the end of a rotation turn
/// is skipped, once. A permission prompt or an elicitation during that turn asks Chase something, so it
/// alerts whoever started the turn. The waiting-alert policy keeps an alert from before the turn.
public struct AutomationTurnLedger: Sendable, Equatable {
  private var origins: [UUID: AgentTurnOrigin] = [:]

  public init() {}

  /// `pane`'s latest turn was started by `origin`; `.owner` (Chase started one) clears it.
  public mutating func record(_ origin: AgentTurnOrigin, pane: UUID) {
    origins[pane] = origin == .owner ? nil : origin
  }

  /// `pane` asks Chase something — a permission prompt or an elicitation (I1b's signals): that wait
  /// alerts, so the turn's origin goes.
  public mutating func waitsOnOwner(pane: UUID) {
    origins[pane] = nil
  }

  /// `pane`'s quiet turn end happened (`WaitingAlertUpdate.quietedTurnEnds`): one skip per turn.
  public mutating func turnEndQuieted(pane: UUID) {
    origins[pane] = nil
  }

  public mutating func forget(pane: UUID) {
    origins[pane] = nil
  }

  /// The panes whose next Working → Waiting change is a rotation turn's end.
  public var quietTurnEnds: Set<UUID> {
    Set(origins.filter { !AutomationTurnRule.raisesWaitingAlert($0.value) }.keys)
  }

  public var current: [UUID: AgentTurnOrigin] { origins }
}
