import AgentSignalsCore
import Foundation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// review-i1a N1 for I1b's wiring of `waitsOnOwner` (MED-7): the signals path tells the turn ledger
/// that a pane asks its owner something the moment the permission or elicitation signal is folded,
/// before the waiting-alert poll first sees the pane Waiting. If the poll saw Waiting first, it would
/// spend the rotation turn's one quiet skip on that wait, and nobody would be told.
final class OwnerWaitOrderTests: XCTestCase {
  private let pane = UUID()
  private let second: UInt64 = 1_000_000_000

  private var permission: [PaneSignalEvent] {
    [.signal(AgentSignal(generation: 1, at: Date(), kind: .permissionRequested(tool: "Bash")))]
  }

  /// What the signals service does with one drain's events, before it publishes anything (N1).
  private func fold(_ events: [PaneSignalEvent], into ledger: inout AutomationTurnLedger) {
    if events.contains(where: \.asksOwner) { ledger.waitsOnOwner(pane: pane) }
  }

  private func poll(_ policy: inout WaitingAlertPolicy, _ ledger: inout AutomationTurnLedger, _ status: PaneStatus, at seconds: UInt64) -> [UUID] {
    let update = policy.update(statuses: [pane: status], visiblePanes: [], quietTurnEnds: ledger.quietTurnEnds, nowNanos: seconds * second)
    update.quietedTurnEnds.forEach { ledger.turnEndQuieted(pane: $0) }
    return update.alerts
  }

  /// ⟲ A permission prompt during a rotation turn: folded before the poll that first sees Waiting, it
  /// alerts.
  func testAPermissionWaitFoldedBeforeThePollAlerts() {
    var ledger = AutomationTurnLedger()
    var policy = WaitingAlertPolicy()
    ledger.record(.rotation, pane: pane)
    XCTAssertEqual(poll(&policy, &ledger, .working, at: 1), [])
    fold(permission, into: &ledger)
    XCTAssertEqual(poll(&policy, &ledger, .waiting(sinceNanos: 2 * second), at: 8), [pane], "the permission wait raised no alert")
  }

  /// Why the order is binding: folded only after that poll, the wait spent the quiet skip and stays silent.
  func testAPermissionWaitFoldedAfterThePollStaysSilent() {
    var ledger = AutomationTurnLedger()
    var policy = WaitingAlertPolicy()
    ledger.record(.rotation, pane: pane)
    _ = poll(&policy, &ledger, .working, at: 1)
    XCTAssertEqual(poll(&policy, &ledger, .waiting(sinceNanos: 2 * second), at: 8), [])
    fold(permission, into: &ledger)
    XCTAssertEqual(poll(&policy, &ledger, .waiting(sinceNanos: 2 * second), at: 9), [])
  }

  /// ⟲ Only a permission prompt or an elicitation asks the owner; a turn end or the idle notice does not.
  func testWhatAsksTheOwner() {
    let kinds: [(AgentSignal.Kind, Bool)] = [
      (.permissionRequested(tool: nil), true), (.notice(.permissionPrompt), true), (.notice(.elicitationDialog), true),
      (.notice(.idlePrompt), false), (.turnEnded(TurnEnd()), false), (.toolStarted(name: nil), false),
    ]
    for (kind, asks) in kinds {
      XCTAssertEqual(PaneSignalEvent.signal(AgentSignal(generation: 1, at: Date(), kind: kind)).asksOwner, asks, "\(kind)")
    }
  }
}
