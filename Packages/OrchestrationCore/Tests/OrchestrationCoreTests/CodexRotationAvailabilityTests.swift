import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8, amendment A1: the three Claude-only checks are gone, each behind "writes on". A Codex pane rotates only with
/// Type into Codex sessions on, at its launch and now; Claude's rule is the same rule, and no looser.
final class CodexRotationAvailabilityTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  // MARK: Rotate Now

  /// ⟲ Mutant: `codexNotYet` back in `refusal`.
  func testRotateNowIsOfferedForCodexWithTypingOn() {
    XCTAssertNil(RotationAvailability.refusal(.rotateNow, use: use(.codex, typing: true), facts: facts()))
    XCTAssertNil(RotationAvailability.refusal(.rotateTo, use: use(.codex, typing: true), facts: facts()))
  }

  /// ⟲ Mutant: rotation offered with the toggle off (`use` not read). The pane launched with it off says how to reach it.
  func testRotateNowIsRefusedForCodexLaunchedWithTypingOff() throws {
    let reason = try XCTUnwrap(RotationAvailability.refusal(.rotateNow, use: use(.codex, typing: false), facts: facts()))
    XCTAssertTrue(reason.contains("Type into Codex sessions off"), reason)
    XCTAssertNotNil(RotationAvailability.refusal(.rotateTo, use: use(.codex, typing: false), facts: facts()))
  }

  /// ⟲ A pane launched with typing on, and it went off since: its live gate refuses in the switch's words.
  func testRotateNowIsRefusedForCodexOnceTypingGoesOff() {
    let off = AgentAutomationUse.of(
      launch: launch(.codex, gate: .allowed), offReason: nil, livePause: .providerWritesOff(.codex))
    XCTAssertEqual(
      RotationAvailability.refusal(.rotateNow, use: off, facts: facts()), WritePause.providerWritesOff(.codex).text)
  }

  /// Show Handoff writes nothing, so typing off refuses it not.
  func testShowHandoffNeedsNoWrites() {
    XCTAssertNil(RotationAvailability.refusal(.showHandoff, use: use(.codex, typing: false), facts: facts(hasHandoff: true)))
  }

  /// The rotation's own refusals still stand after the use's: a Codex pane that runs a rotation runs one.
  func testTheOwnRefusalsStandForCodex() {
    XCTAssertEqual(
      RotationAvailability.refusal(.rotateNow, use: use(.codex, typing: true), facts: facts(status: RotationStatus(phase: .awaitingReady))),
      RotationAvailability.running)
    XCTAssertEqual(
      RotationAvailability.refusal(.rotateNow, use: use(.codex, typing: true), facts: facts(canLaunch: false)),
      RotationAvailability.noReplaySeam)
  }

  // MARK: Following through

  /// ⟲ Mutants: Codex still refused (the old provider check), and the toggle not read (`use` dropped).
  func testACodexPaneFollowsThroughOnlyWithTypingOn() {
    XCTAssertTrue(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: use(.codex, typing: true)))
    XCTAssertFalse(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: use(.codex, typing: false)))
    XCTAssertFalse(
      RotationAvailability.canFollowThrough(
        canLaunchSuccessor: true,
        use: .of(launch: launch(.codex, gate: .allowed), offReason: nil, livePause: .providerWritesOff(.codex))))
  }

  /// ⟲ Mutant: Claude's canFollowThrough loosened. A paused or reads-only Claude pane stays out, and so does any pane
  /// with no replay seam.
  func testClaudeFollowsThroughByTheSameRuleAsBefore() {
    let full = AgentAutomationUse.of(launch: launch(.claude, gate: .allowed), offReason: nil)
    XCTAssertTrue(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: full))
    XCTAssertFalse(RotationAvailability.canFollowThrough(canLaunchSuccessor: false, use: full))
    let paused = AgentAutomationUse.of(
      launch: launch(.claude, gate: .allowed), offReason: nil,
      livePause: .contractChanged(.claude, version: "2.1.310", findings: ["A finding."]))
    XCTAssertFalse(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: paused))
    XCTAssertFalse(RotationAvailability.canFollowThrough(canLaunchSuccessor: true, use: .off("Automation is off.")))
  }

  // MARK: An open turn reads busy

  /// ⟲ A13's named mutant: a Codex open turn not read as busy. No hold names it here: the machine's phase alone must.
  func testACodexPaneWithAnOpenTurnReadsBusy() {
    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(.codex, state: .atPrompt(since: Self.t0), holds: [], isTurnOpen: true)),
      .busy(InjectionHold.agentWorking.text))
  }

  /// ⟲ The same mutant: a full context reported while the turn runs is no safe point for a built handoff, which would
  /// end the turn. The same for a limit and a failed turn.
  func testACodexFullContextOrLimitWithAnOpenTurnReadsBusy() {
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .unknown, resetsAt: nil, observedAt: Self.t0)
    let exhaustion = ContextExhaustion(source: .failedTurn, requestTokens: nil, limitTokens: nil)
    for state: AgentInputState in [
      .contextExhausted(exhaustion), .limitBlocked(hit),
    ] {
      XCTAssertEqual(
        RotationObservationMaker.input(of: pane(.codex, state: state, holds: [], isTurnOpen: true)),
        .busy(InjectionHold.agentWorking.text), "\(state)")
    }
  }

  /// What a Claude pane read before, it still reads.
  func testClaudeReadsTheSame() {
    XCTAssertEqual(
      RotationObservationMaker.input(of: pane(.claude, state: .atPrompt(since: Self.t0), holds: [], isTurnOpen: true)),
      .busy(InjectionHold.agentWorking.text))
    XCTAssertEqual(RotationObservationMaker.input(of: pane(.claude, state: .atPrompt(since: Self.t0), holds: [], isTurnOpen: false)), .atPrompt)
    XCTAssertEqual(RotationObservationMaker.input(of: pane(.codex, state: .atPrompt(since: Self.t0), holds: [], isTurnOpen: false)), .atPrompt)
  }

  // MARK: Helpers

  private func launch(_ provider: Provider, gate: WriteGate) -> AgentLaunchFacts {
    AgentLaunchFacts(provider: provider, writeGate: gate, lineage: .usable)
  }

  private func use(_ provider: Provider, typing: Bool) -> AgentAutomationUse {
    .of(launch: launch(provider, gate: typing ? .allowed : .paused(.providerWritesOff(provider))), offReason: nil)
  }

  private func facts(
    hasHandoff: Bool = false, canLaunch: Bool = true, status: RotationStatus? = .nominal
  ) -> RotationAvailability.Facts {
    RotationAvailability.Facts(
      isActiveGeneration: true, canLaunchSuccessor: canLaunch, status: status, hasExited: false, hasHandoff: hasHandoff)
  }

  private func pane(_ provider: Provider, state: AgentInputState, holds: [InjectionHold]?, isTurnOpen: Bool) -> RotationPaneReading {
    RotationPaneReading(
      agent: agent, provider: provider, state: state, holds: holds,
      reading: ContextReading(
        provider: provider, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
        observedAt: nil, source: .none, reason: "No reading yet."),
      lastCleanTurnEndAt: nil, isTurnOpen: isTurnOpen, dependents: .none)
  }
}
