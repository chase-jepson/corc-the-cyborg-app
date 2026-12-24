import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the matrix plan, per-account turn ledger (R2 enforcement), and the mandatory
/// pre-run print gate. All pure — no session, no provider usage.
final class MessagingPreflightTests: XCTestCase {
  private let plan = MatrixPlan()
  private var preflight: LiveRunPreflight { LiveRunPreflight(plan: plan) }

  // MARK: - Matrix shape.

  func testMatrixHasSixteenCellsWithFourCanaries() {
    XCTAssertEqual(plan.cells.count, 16)
    XCTAssertEqual(plan.cells.filter(\.isCanary).count, 4, "the four self-pairs are the canaries")
  }

  func testDaySplitAssignsCanariesAndCodexRecipientsToDay1() {
    // Every self-pair and every Codex-recipient cell is day 1; Claude-recipient cross cells are day 2.
    for cell in plan.cells {
      if cell.isCanary || cell.recipient.provider == "codex" {
        XCTAssertEqual(cell.day, .day1, "\(cell.sender.rawValue)->\(cell.recipient.rawValue) is day 1")
      } else {
        XCTAssertEqual(cell.day, .day2, "\(cell.sender.rawValue)->\(cell.recipient.rawValue) is day 2")
      }
    }
  }

  // MARK: - R2 cap: every account clears, Claude Work binding.

  func testEveryAccountClearsR2CapWithClaudeWorkBinding() {
    XCTAssertTrue(plan.clearsR2Cap(), "every account's per-day planned turns clear its 25% cap")
    // Claude Work (Max 5x) is the binding constraint: window 120 → cap 30.
    XCTAssertEqual(plan.r2Cap(for: .claudeWork), 30)
    XCTAssertLessThanOrEqual(plan.plannedTurns(for: .claudeWork, on: .day1), 30)
    XCTAssertLessThanOrEqual(plan.plannedTurns(for: .claudeWork, on: .day2), 30)
    // And its planned load is non-trivial (it really does participate on both days).
    XCTAssertGreaterThan(plan.plannedTurns(for: .claudeWork, on: .day1), 0)
    XCTAssertGreaterThan(plan.plannedTurns(for: .claudeWork, on: .day2), 0)
  }

  // MARK: - The pre-run print carries the required sections + the Claude Work binding line.

  func testPreRunPrintContainsMatrixTurnTableR2AndDaySplit() {
    let printed = preflight.renderPreRunPrint()
    XCTAssertTrue(printed.contains(LiveRunPreflight.matrixHeader))
    XCTAssertTrue(printed.contains(LiveRunPreflight.turnTableHeader))
    XCTAssertTrue(printed.contains(LiveRunPreflight.r2Header))
    XCTAssertTrue(printed.contains(LiveRunPreflight.daySplitHeader))
    XCTAssertTrue(printed.contains("claude-work"))
    XCTAssertTrue(printed.contains("binding (Max 5x)"), "the binding constraint is called out")
    XCTAssertFalse(printed.contains(" NO"), "no account shows NO — every account clears the cap")
  }

  // MARK: - Mutation 7: the pre-run print is mandatory — a suppressed print fails the gate.

  func testPreRunPrintGatekeeperAuthorizesOnlyWithCompletePrint() {
    XCTAssertTrue(
      preflight.authorizesLiveLegs(),
      "a complete pre-run print with every account clearing the cap authorizes the live legs")
  }

  // Negative direction: the gate must DENY when an account cannot clear the R2 cap. Without this, a
  // constant `return true` on authorizesLiveLegs() would survive the suite (RED-captured: stubbing it
  // to `return true` fails this assertion).
  func testPreRunPrintGatekeeperDeniesWhenAnAccountCannotClearTheCap() {
    // Starve Claude Work's window to 4 turns → cap 1; its real day-1 load far exceeds 1.
    let starved = LiveRunPreflight(plan: MatrixPlan(windowOverride: [.claudeWork: 4]))
    XCTAssertFalse(starved.plan.clearsR2Cap(), "the starved plan cannot clear the cap")
    XCTAssertFalse(
      starved.authorizesLiveLegs(),
      "the gate DENIES live legs when any account cannot clear the R2 cap")
  }

  // MARK: - Mutation 6: the turn ledger aborts a charge that would break the R2 cap.

  func testTurnLedgerAbortsWhenChargeExceedsCap() {
    let ledger = TurnLedger(caps: [.claudeWork: 30])

    // A charge within the cap is accepted.
    guard case .charged(let after) = ledger.charge(20, to: .claudeWork) else {
      return XCTFail("a charge within the cap must be accepted")
    }
    XCTAssertEqual(after.usedTurns(for: .claudeWork), 20)

    // A charge that would exceed the cap aborts (→ blocked-class per O-2), it does not overspend.
    guard case .wouldExceedCap(let account, let used, let cap, let requested) =
      after.charge(15, to: .claudeWork)
    else {
      return XCTFail("a charge that would break the R2 cap must abort, not overspend")
    }
    XCTAssertEqual(account, .claudeWork)
    XCTAssertEqual(used, 20)
    XCTAssertEqual(cap, 30)
    XCTAssertEqual(requested, 15)
  }

  // MARK: - Phase 2: env-gated canary-label allowlist (scopes the live canary to a designated subset).

  func testCanarySelectionDefaultsToAllAccountsWhenEnvUnsetOrBlank() throws {
    // Backward-compatible: no env (or a blank one) → the full matrix, UNCHANGED.
    XCTAssertEqual(try CanaryLabelSelection.selectedAccounts(from: [:]), MessagingAccount.allCases)
    XCTAssertEqual(
      try CanaryLabelSelection.selectedAccounts(from: ["COMMANDOS_CANARY_LABELS": "   "]),
      MessagingAccount.allCases, "a blank allowlist is treated as unset — the full matrix")
  }

  func testCanarySelectionRunsOnlyTheNamedSubsetInMatrixOrder() throws {
    XCTAssertEqual(
      try CanaryLabelSelection.selectedAccounts(from: ["COMMANDOS_CANARY_LABELS": "claude-work"]),
      [.claudeWork], "a single-label allowlist selects exactly that account")
    // Whitespace tolerated, duplicates collapse, order follows allCases (deterministic — not input order).
    XCTAssertEqual(
      try CanaryLabelSelection.selectedAccounts(
        from: ["COMMANDOS_CANARY_LABELS": " codex-work , claude-work , codex-work "]),
      [.claudeWork, .codexWork])
  }

  func testCanarySelectionOmittingClaudePersonalNeverYieldsItSoTheIdleLoopNeverBuildsItsAdapter() throws {
    // THE Phase-2 safety property: the live idle loop iterates EXACTLY this selection to CONSTRUCT adapters,
    // so a label omitted here is never built, never launched, never path-validated. claude-personal near its
    // weekly cap must be excludable with certainty.
    let selected = try CanaryLabelSelection.selectedAccounts(
      from: ["COMMANDOS_CANARY_LABELS": "claude-work,codex-personal,codex-work"])
    XCTAssertFalse(
      selected.contains(.claudePersonal),
      "an omitted label is never selected → the idle loop never constructs a claude-personal adapter")
    XCTAssertEqual(selected, [.claudeWork, .codexPersonal, .codexWork])
  }

  func testCanarySelectionRejectsAnUnknownLabelLoudlyNeverSilentlyMisScopes() {
    // A typo must FAIL, never silently fall back to the whole matrix (which would spend an omitted account).
    XCTAssertThrowsError(
      try CanaryLabelSelection.selectedAccounts(
        from: ["COMMANDOS_CANARY_LABELS": "claude-work,claude_personal"])
    ) { error in
      XCTAssertEqual(error as? CanaryLabelSelectionError, .unknownLabel("claude_personal"))
    }
  }
}
