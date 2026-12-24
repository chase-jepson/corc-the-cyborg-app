import Foundation
import OrchestrationCore

// The banner board itself is OrchestrationCore's `PaneAutomationBoard`, observed by pane (review-f1 B8).

/// Who started each agent pane's latest turn (PF11, MED-7); the rules are `AutomationTurnLedger`'s,
/// tested in OrchestrationCore. The services that start turns record them — F2 for a message, F3 for the
/// handoff request and a successor's kickoff ("Continue" is real work, Q2) — I1b's signals say when a pane asks Chase
/// something, and the waiting-alert monitor reads them and reports each quieted turn end. A pane with no
/// record is Chase's.
@MainActor
final class AutomationTurnOrigins {
  private var ledger = AutomationTurnLedger()

  /// `pane`'s latest turn was started by `origin`. Record `.owner` when Chase starts one.
  func record(_ origin: AgentTurnOrigin, pane: UUID) {
    ledger.record(origin, pane: pane)
  }

  /// A permission prompt or an elicitation in `pane` (I1b): that wait alerts, whoever started the turn.
  func waitsOnOwner(pane: UUID) {
    ledger.waitsOnOwner(pane: pane)
  }

  /// The waiting-alert monitor skipped `pane`'s rotation turn end: one skip per turn.
  func turnEndQuieted(pane: UUID) {
    ledger.turnEndQuieted(pane: pane)
  }

  func forget(pane: UUID) {
    ledger.forget(pane: pane)
  }

  /// The panes whose next Working → Waiting change is a rotation turn's end.
  var quietTurnEnds: Set<UUID> { ledger.quietTurnEnds }

  var current: [UUID: AgentTurnOrigin] { ledger.current }
}
