import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Corc lets go of "can't tell" after 30 quiet minutes (Chase, 2026-11-05: "Let go after 30 quiet min"). The hold's rule, in the verdict. Only `.cantTell` passes, only with no activity for that long, and a
/// visible approval still holds. The activity itself is read on real files in `CodexSubAgentFilesTests`.
final class CodexSubAgentQuietTests: XCTestCase {
  private static let quiet = CodexSubAgentDoubt.quietSeconds
  private let start = Clock.at(1000)
  private var mainConversation: VerdictContext {
    VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .mainConversation)
  }

  private func machine(_ liveness: CodexSubAgentLiveness = .cantTell, provider: Subscription = .codexPersonal) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: provider, generation: 1).seeingCodexSubAgents(liveness).notingCodexActivity(at: start)
  }

  private func holds(_ machine: AgentInputStateMachine, kind: WriteKind, at seconds: TimeInterval, context: VerdictContext? = nil, checkpoint: VerdictCheckpoint = .beforePaste) -> [InjectionHold] {
    machine.injectionVerdict(for: kind, checkpoint: checkpoint, now: start.addingTimeInterval(seconds), context: context ?? mainConversation).holds
  }

  func testTheConstantAndTheWordsAgree() {
    XCTAssertEqual(Self.quiet, 30 * 60)
    XCTAssertEqual(CodexSubAgentDoubt.wentOn, "Corc went on: this session was quiet for 30 minutes and Corc couldn't tell whether its sub-agent had ended.")
  }

  /// ⟲ Mutants "it never lets go", "it lets go early": one second short every kind but Deliver Now holds, at both checks. At 30 minutes none does. The limit's continue included: M3 says that hold must cover it.
  func testEveryKindPassesAtThirtyQuietMinutes() {
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeEnter] {
        XCTAssertEqual(holds(machine(), kind: kind, at: Self.quiet - 1, checkpoint: checkpoint).contains(.codexSubAgentUnclear), kind != .deliverNow, "\(kind) \(checkpoint)")
        XCTAssertFalse(holds(machine(), kind: kind, at: Self.quiet, checkpoint: checkpoint).contains(.codexSubAgentUnclear), "\(kind) \(checkpoint)")
      }
    }
  }

  /// ⟲ Mutant "any doubt or run passes": `.running` and `.checking` hold whatever the time. Chase's 11-03 ruling stands: a sub-agent known to run is never passed, by a click or by a clock.
  func testARunningSubAgentNeverPasses() {
    for kind in WriteKind.allCases {
      XCTAssertTrue(holds(machine(.running), kind: kind, at: 100 * 3600).contains(.codexSubAgentRunning), "\(kind)")
      XCTAssertTrue(holds(machine(.checking), kind: kind, at: 100 * 3600).contains(.codexSubAgentChecking), "\(kind)")
    }
    XCTAssertFalse(machine(.running).isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(100 * 3600)))
    XCTAssertFalse(machine(.none).isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(100 * 3600)), "nothing to let go of")
  }

  /// ⟲ Mutant "the doubt's pass passes the screen": an approval that shows holds by its own rule, at every kind, at both checks, whatever the time. Corc's Enter must not answer it.
  func testAVisibleApprovalStillHolds() {
    for approval in CodexApprovalKind.allCases {
      let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .approval(approval))
      for kind in WriteKind.allCases {
        for checkpoint in [VerdictCheckpoint.beforePaste, .beforeEnter] {
          let found = holds(machine(), kind: kind, at: Self.quiet + 1, context: context, checkpoint: checkpoint)
          XCTAssertTrue(found.contains(approval.hold), "\(approval) \(kind) \(checkpoint): \(found)")
          XCTAssertFalse(found.contains(.codexSubAgentUnclear))
        }
      }
    }
  }

  /// ⟲ It passes that hold and no other: a key's hold, a sub-agent's view and a breaker stand.
  func testItPassesNothingElse() {
    let view = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .subAgent(label: nil))
    XCTAssertTrue(holds(machine(), kind: .message, at: Self.quiet + 1, context: view).contains(.codexSubAgentShown))
    XCTAssertEqual(
      holds(machine(), kind: .message, at: Self.quiet + 1),
      holds(machine(.none), kind: .message, at: Self.quiet + 1), "as with no doubt at all")
  }

  /// ⟲ Mutant "the key doesn't count". An owner's key starts the 30 minutes again.
  func testAKeyStartsItAgain() {
    let keyed = machine().recordingUserInput(at: start.addingTimeInterval(Self.quiet - 1), isSubmitKey: false)
    XCTAssertFalse(keyed.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet)))
    XCTAssertFalse(keyed.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(2 * Self.quiet - 2)))
    XCTAssertTrue(keyed.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(2 * Self.quiet - 1)))
  }

  /// ⟲ Mutant "a turn start doesn't count": a turn that started in the pane starts it again, while it stays open and after a prompt.
  func testATurnStartStartsItAgain() {
    let at = start.addingTimeInterval(Self.quiet - 1)
    let turn = machine().applying(AgentSignal(generation: 1, at: at, kind: .turnStarted(turnID: "t1")))
    XCTAssertFalse(turn.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet)))
    XCTAssertTrue(turn.isCodexSubAgentDoubtLetGo(now: at.addingTimeInterval(Self.quiet)))
  }

  /// ⟲ Mutant "the last stamp wins": an older stamp read late never moves it back.
  func testTheNewestActivityCounts() {
    let late = machine().notingCodexActivity(at: start.addingTimeInterval(100)).notingCodexActivity(at: start)
    XCTAssertFalse(late.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet)))
    XCTAssertTrue(late.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet + 100)))
  }

  /// ⟲ Mutant "no activity known means quiet": with nothing to count from it holds. A launch time nobody knows is nothing.
  func testWithNothingToCountFromItHolds() {
    let unknown = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).seeingCodexSubAgents(.cantTell).notingCodexActivity(at: .distantPast)
    XCTAssertFalse(unknown.isCodexSubAgentDoubtLetGo(now: start))
    XCTAssertTrue(holds(unknown, kind: .message, at: 100 * 3600).contains(.codexSubAgentUnclear))
  }

  /// Claude's panes have no such hold, and an exited CLI has nothing to go on with.
  func testOnlyALiveCodexPane() {
    XCTAssertFalse(machine(provider: .claudePersonal).isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet)))
    let exited = machine().applying(AgentSignal(generation: 1, at: start, kind: .sessionEnded(reason: nil)))
    XCTAssertFalse(exited.isCodexSubAgentDoubtLetGo(now: start.addingTimeInterval(Self.quiet)))
  }

  /// ⟲ The whole path on the fake Codex: a message writes no byte while Corc can't tell, and goes in after 30 quiet minutes.
  func testAMessageGoesInAfterThirtyQuietMinutes() async throws {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    try await pane.subAgentRecord(
      "event_msg",
      ["type": "item_completed", "item": ["type": "SubAgentActivity", "id": "call_1", "kind": "started", "agent_thread_id": "00000000-0000-4000-8000-00000000c9a4"]])
    await pane.advance(2)
    let held = await pane.runner().run(try messageWrite(), into: pane, writeAhead: QuietAhead())
    XCTAssertEqual(held, .notWritten(InjectionHold.codexSubAgentUnclear.text))
    await pane.advance(Self.quiet)
    let sent = await pane.runner().run(try messageWrite(), into: pane, writeAhead: QuietAhead())
    guard case .recorded = sent else { return XCTFail("\(sent)") }
  }
}

private struct QuietAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
