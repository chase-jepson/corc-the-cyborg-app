import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Chase's Q117 (2026-10-12): the owner's own `/compact` leaves the session alone — with auto-compact off, it is
/// how he keeps a session. Only a compaction the CLI starts on its own marks the generation for rotation. Claude
/// says whose it was (`PostCompact.trigger`, "manual" or "auto"); a Codex record never does, so the turn tells:
/// one that only compacts and ends with no reply is the owner's `/compact` (C0b2 delta 5).
final class RotationOwnCompactionTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let agent = AgentRef(agentID: AgentID(), generation: .first)

  private func signal(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> PaneSignalEvent {
    .signal(AgentSignal(generation: agent.generation.rawValue, at: Self.t0.addingTimeInterval(seconds), kind: kind))
  }

  private func fold(_ provider: Provider, _ events: [PaneSignalEvent]) -> RotationPaneFold {
    RotationPaneFold(provider: provider).applying(events, lastPromptInputAt: nil).fold
  }

  private func decision(_ fold: RotationPaneFold) -> PolicyDecision {
    let observation = RotationObservation(
      agent: agent, work: fold.work(now: Self.t0.addingTimeInterval(100)), input: .atPrompt,
      settings: RotationTrigger(minimumNotice: 0))
    return RotationTriggerPolicy().decide(PolicyInput(observation: observation, now: Self.t0.addingTimeInterval(100)))
  }

  // MARK: Claude

  /// ⟲ The owner's `/compact` (Claude runs no turn for it) marks nothing, and no rotation is due; Claude's own
  /// compaction later in the same generation marks it, and the compaction trigger fires.
  func testClaudesOwnCompactionCountsAndTheOwnersDoesNot() {
    let owners = fold(.claude, [
      signal(.promptSubmitted(promptID: "p1", markers: []), at: 0),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p1", replyHead: "done", replyLength: 4)), at: 10),
      signal(.compactionStarted, at: 20),
      signal(.compactionFinished(postTokens: nil, byOwner: true), at: 25),
    ])
    XCTAssertFalse(owners.compacted, "the owner's /compact marked the session for rotation")
    XCTAssertEqual(decision(owners), .nominal)

    let claudes = owners.applying([
      signal(.promptSubmitted(promptID: "p2", markers: []), at: 30),
      signal(.compactionStarted, at: 35),
      signal(.compactionFinished(postTokens: nil, byOwner: false), at: 40),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p2", replyHead: "ok", replyLength: 2)), at: 50),
    ], lastPromptInputAt: nil).fold
    XCTAssertTrue(claudes.compacted)
    guard case .start(let plan, _) = decision(claudes) else { return XCTFail("\(decision(claudes))") }
    XCTAssertEqual(plan.reason, .compaction)
  }

  /// ⟲ A compaction whose `PostCompact` named no owner — "auto", or no word — counts, as before Q117.
  func testAClaudeCompactionThatNamesNoOwnerCounts() {
    XCTAssertTrue(fold(.claude, [signal(.compactionFinished(postTokens: nil), at: 0)]).compacted)
  }

  // MARK: Codex (the providers stay interchangeable)

  /// ⟲ Codex's `/compact` is a turn of its own that only compacts and ends with no reply: the owner's. It marks
  /// nothing, and it is no turn for the budget.
  func testCodexsCompactionOnlyTurnIsTheOwners() {
    let owners = fold(.codex, [
      signal(.turnStarted(turnID: "t1"), at: 0),
      signal(.compactionFinished(postTokens: nil), at: 3),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1")), at: 4),
    ])
    XCTAssertFalse(owners.compacted, "the owner's Codex /compact marked the session for rotation")
    XCTAssertEqual(owners.turns, 0)
    XCTAssertEqual(decision(owners), .nominal)
  }

  /// ⟲ A compaction inside a Codex turn that goes on to answer is Codex's own.
  func testACodexCompactionInATurnThatAnswersIsCodexsOwn() {
    let running = fold(.codex, [signal(.turnStarted(turnID: "t1"), at: 0), signal(.compactionFinished(postTokens: nil), at: 3)])
    XCTAssertFalse(running.compacted, "undecided while the turn runs")
    let end = AgentSignal.Kind.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1", replyHead: "done", replyLength: 4))
    XCTAssertTrue(running.applying([signal(end, at: 9)], lastPromptInputAt: nil).fold.compacted)
  }

  /// ⟲ CX8: what can't be told leaves the session alone (Q117): a turn that fails or is aborted with no trigger to name it, such as the owner's own
  /// `/compact` he stops with Esc; and a compaction with no turn open. With its turn named as a prompt's or a goal's, a failed or aborted turn says Codex's own.
  func testACodexCompactionThatCantBeToldLeavesTheSessionAlone() {
    let ends: [(String, AgentSignal.Kind)] = [
      ("a failure", .turnFailed(AgentSignalsCore.TurnFailure(error: "overloaded", kind: .other))),
      ("an abort", .turnAborted(turnID: "t1")),
    ]
    for (name, end) in ends {
      let unnamed = fold(.codex, [signal(.turnStarted(turnID: "t1"), at: 0), signal(.compactionFinished(postTokens: nil), at: 3)])
      XCTAssertFalse(unnamed.applying([signal(end, at: 9)], lastPromptInputAt: nil).fold.compacted, name)
      let named = fold(.codex, [signal(.turnStarted(turnID: "t1"), at: 0), signal(.compactionFinished(postTokens: nil, isCLIsOwn: true), at: 3)])
      XCTAssertFalse(named.compacted, "\(name): undecided while the turn runs")
      XCTAssertTrue(named.applying([signal(end, at: 9)], lastPromptInputAt: nil).fold.compacted, name)
    }
    XCTAssertFalse(fold(.codex, [signal(.compactionFinished(postTokens: nil), at: 0)]).compacted, "no turn open")
  }

  /// ⟲ Chase's G3 refinement ("No, wait for 70 %"): a compaction in a goal's own turn counts for nothing, however that turn ends.
  func testACompactionDuringAGoalCountsForNothing() {
    let during = [signal(.turnStarted(turnID: "t1"), at: 0), signal(.compactionFinished(postTokens: nil, isDuringGoal: true), at: 3)]
    let ends: [AgentSignal.Kind] = [
      .turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1", replyHead: "done", replyLength: 4)),
      .turnFailed(AgentSignalsCore.TurnFailure(error: "overloaded", kind: .other)),
      .turnAborted(turnID: "t1"),
    ]
    for end in ends {
      XCTAssertFalse(fold(.codex, during + [signal(end, at: 9)]).compacted, "\(end)")
    }
  }

  /// ⟲ The undecided compaction belongs to its own turn only: a later compaction-only turn does not take back a
  /// count already made, and an owner's turn leaves nothing behind for the next turn's end.
  func testACodexCompactionIsDecidedByItsOwnTurn() {
    let owners = fold(.codex, [
      signal(.turnStarted(turnID: "t1"), at: 0),
      signal(.compactionFinished(postTokens: nil), at: 3),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1")), at: 4),
      signal(.turnStarted(turnID: "t2"), at: 10),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t2", replyHead: "done", replyLength: 4)), at: 20),
    ])
    XCTAssertFalse(owners.compacted, "the owner's compaction was counted at the next turn's end")

    let codexs = fold(.codex, [
      signal(.turnStarted(turnID: "t1"), at: 0),
      signal(.compactionFinished(postTokens: nil), at: 3),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t1", replyHead: "done", replyLength: 4)), at: 4),
      signal(.turnStarted(turnID: "t2"), at: 10),
      signal(.compactionFinished(postTokens: nil), at: 13),
      signal(.turnEnded(AgentSignalsCore.TurnEnd(turnID: "t2")), at: 14),
    ])
    XCTAssertTrue(codexs.compacted, "a count once made stays for the generation")
  }
}
