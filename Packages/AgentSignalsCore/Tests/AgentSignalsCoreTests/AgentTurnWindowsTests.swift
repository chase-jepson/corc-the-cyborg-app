import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-mark6 item 1: each turn of a generation, from its first sign of work to the earliest word of its end, as the rotation's scan reads it to tell the agent's work from what the
/// CLI starts for itself. A birth inside a turn, up to the margin before its end, is the agent's; any other is not.
final class AgentTurnWindowsTests: XCTestCase {
  private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000 + seconds) }

  // MARK: The windows

  /// ⟲ Mutant "the end has no margin": inside a turn from its start to `lag` before its end; an open turn from its start on. Before the start, in the margin, at the end and after
  /// it, not inside.
  func testABirthIsInsideATurnFromItsStartToTheMarginBeforeItsEnd() {
    let turns = AgentTurnWindows().opening(at: at(10)).closing(at: at(40))

    XCTAssertTrue(turns.isInsideATurn(at(10), lag: 15), "at the start")
    XCTAssertTrue(turns.isInsideATurn(at(24.9), lag: 15))
    for seconds: TimeInterval in [9.9, 25, 30, 40, 41, 500] {
      XCTAssertFalse(turns.isInsideATurn(at(seconds), lag: 15), "\(seconds)")
    }
    XCTAssertTrue(turns.isInsideATurn(at(39.9), lag: 0), "no margin")
    let open = turns.opening(at: at(100))
    XCTAssertTrue(open.isInsideATurn(at(100), lag: 15))
    XCTAssertTrue(open.isInsideATurn(at(9_000), lag: 15), "a turn that runs")
    XCTAssertFalse(open.isInsideATurn(at(60), lag: 15), "between turns")
    XCTAssertFalse(AgentTurnWindows.none.isInsideATurn(at(10), lag: 15), "no turn known")
  }

  /// ⟲ Mutant "the open turn stays": a turn that starts while one is still open drops the open one. Nothing born in it can be placed: its end never came.
  func testATurnThatStartsOnAnOpenOneDropsIt() {
    let turns = AgentTurnWindows().opening(at: at(10)).opening(at: at(100))

    XCTAssertEqual(turns.windows, [AgentTurnWindows.Window(start: at(100), end: nil)])
    XCTAssertFalse(turns.isInsideATurn(at(50), lag: 15))
  }

  /// The newest `limit` turns are kept; a start before the last end begins at that end; a close with none open changes nothing.
  func testTheWindowsAreBoundedAndInOrder() {
    var turns = AgentTurnWindows()
    for index in 0..<(AgentTurnWindows.limit + 10) {
      turns = turns.opening(at: at(Double(index) * 100)).closing(at: at(Double(index) * 100 + 50))
    }
    XCTAssertEqual(turns.windows.count, AgentTurnWindows.limit)
    XCTAssertEqual(turns.windows.first?.start, at(1_000))
    XCTAssertFalse(turns.isInsideATurn(at(10), lag: 0), "older than the oldest turn kept")

    let early = turns.opening(at: at(0))
    XCTAssertEqual(early.windows.last?.start, turns.windows.last?.end)
    XCTAssertEqual(turns.closing(at: at(99_999)), turns)
  }

  // MARK: What the machine records

  private func signal(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> AgentSignal {
    AgentSignal(generation: 1, at: at(seconds), kind: kind)
  }

  private func machine(_ subscription: Subscription, _ signals: [AgentSignal]) -> AgentInputStateMachine {
    signals.reduce(AgentInputStateMachine(subscription: subscription, generation: 1)) { $0.applying($1) }
  }

  /// ⟲ Mutant "no window": a Claude turn runs from its prompt to its `Stop`'s own time; a turn Claude starts for a finished background task, and a failed turn, the same. The session's
  /// start is no turn.
  func testClaudesTurnsRunFromTheirPromptToTheirEnd() {
    let failure = TurnFailure(error: "server_error", kind: .other)
    let recorded = machine(.claudePersonal, [
      signal(.sessionStarted(.startup), at: 0),
      signal(.promptSubmitted(promptID: "p1", markers: []), at: 10),
      signal(.toolStarted(name: "Bash"), at: 12),
      signal(.toolFinished(name: "Bash"), at: 13),
      signal(.turnEnded(TurnEnd(promptID: "p1")), at: 40),
      signal(.automaticPrompt(promptID: "p2"), at: 100),
      signal(.turnEnded(TurnEnd(promptID: "p2")), at: 130),
      signal(.promptSubmitted(promptID: "p3", markers: []), at: 200),
      signal(.turnFailed(failure), at: 230),
    ])

    XCTAssertEqual(recorded.turnWindows.windows, [
      AgentTurnWindows.Window(start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(12), end: at(13))]),
      AgentTurnWindows.Window(start: at(100), end: at(130)), AgentTurnWindows.Window(start: at(200), end: at(230)),
    ])
  }

  // MARK: The pane's own tool calls (lane-mark7 item 2)

  /// A Claude turn from 10 to 40 with one tool call from 39.2 to 39.6, as a background Bash job's: `PreToolUse`, the job, `PostToolUse` at once, a one-line reply.
  private var turnWithALateToolCall: AgentTurnWindows {
    AgentTurnWindows().opening(at: at(10)).startingToolCall(nil, at: at(39.2)).endingToolCall(nil, at: at(39.6)).closing(at: at(40))
  }

  /// ⟲ Mutants "no tool calls" and "no end margin for a tool call": in a turn's last `lag`, a birth inside one of the pane's own tool calls is the agent's work, at the call's start,
  /// inside it and at its end. One outside every call is the CLI's own there (the stall side), and so is one inside a call less than `toolCallEndMargin` before the turn's end.
  /// Before the margin, the turn alone decides, as before.
  func testABirthInsideAToolCallIsWorkInTheTurnsLastMoments() {
    let turns = turnWithALateToolCall
    XCTAssertEqual(turns.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(39.2), end: at(39.6))])
    for seconds: TimeInterval in [39.2, 39.5, 39.6] {
      XCTAssertTrue(turns.isInsideATurn(at(seconds), lag: 2), "\(seconds): inside the call")
    }
    for seconds: TimeInterval in [38.5, 39.1, 39.7, 39.98, 40, 41] {
      XCTAssertFalse(turns.isInsideATurn(at(seconds), lag: 2), "\(seconds): outside every call, in the margin or after the end")
    }
    XCTAssertTrue(turns.isInsideATurn(at(37.9), lag: 2), "before the margin, the turn decides")

    let lastInstant = AgentTurnWindows().opening(at: at(10)).startingToolCall(nil, at: at(39.85)).endingToolCall(nil, at: at(39.99)).closing(at: at(40))
    XCTAssertTrue(lastInstant.isInsideATurn(at(39.89), lag: 2), "0.11 s before the end")
    XCTAssertFalse(lastInstant.isInsideATurn(at(39.95), lag: 2), "0.05 s before the end: inside the call, inside the margin")
    XCTAssertEqual(AgentTurnWindows.toolCallEndMargin, 0.1)
  }

  /// ⟲ Mutants "a call with no end is dropped", "an end Corc never saw start ends one" and "Claude pairs by count": calls that ran side by side are one stretch, to the end that left
  /// none running, by the id their records name (Claude's `tool_use_id`, Codex's `call_id`), and by count among lines that name none (an older helper's). A call still running at the
  /// turn's end, as a denied or failed call is (lane-mark9 item 1), runs to that end less `toolCallEndMargin`: it was left out before, so a job the agent started after it read as the
  /// CLI's own between turns, which retire ended unasked (review-mark3 F1). A turn that starts on top of an open one drops it with its calls: its end never came. A call while no turn
  /// is open is none, and an end record for a call that never started here ends nothing.
  func testToolCallsAreTheirStretchesAndAnUnendedOneRunsToTheTurnsEnd() {
    let counted = AgentTurnWindows().opening(at: at(10))
      .startingToolCall(nil, at: at(12)).startingToolCall(nil, at: at(13)).endingToolCall(nil, at: at(14)).endingToolCall(nil, at: at(15))
      .startingToolCall(nil, at: at(20))
      .closing(at: at(40))
    XCTAssertEqual(counted.windows, [
      AgentTurnWindows.Window(
        start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(12), end: at(15)), AgentTurnWindows.ToolCall(start: at(20), end: at(39.9))]),
    ])
    XCTAssertTrue(counted.isInsideATurn(at(39), lag: 2), "the call from 20 never ended: it runs to the turn's end")
    XCTAssertFalse(counted.isInsideATurn(at(39.95), lag: 2), "the end's own batch stays out")

    // Claude's denied `Write` at 12 (a `PreToolUse`, never a `PostToolUse`), then a `Bash` from 30 to 31: the Bash's end leaves the Write running.
    let denied = AgentTurnWindows(provider: .claude).opening(at: at(10))
      .startingToolCall("toolu_W", at: at(12)).startingToolCall("toolu_B", at: at(30)).endingToolCall("toolu_B", at: at(31)).endingToolCall("toolu_Z", at: at(32))
      .closing(at: at(40))
    XCTAssertEqual(denied.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(12), end: at(39.9))])

    let codex = AgentTurnWindows(provider: .codex).opening(at: at(10))
      .startingToolCall("a", at: at(12)).startingToolCall("b", at: at(13)).endingToolCall("a", at: at(14)).endingToolCall("zz", at: at(14.5))
      .endingToolCall("b", at: at(16))
      .closing(at: at(40))
    XCTAssertEqual(codex.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(12), end: at(16))])
    let earlyEnd = AgentTurnWindows(provider: .codex).opening(at: at(10)).startingToolCall("a", at: at(30)).endingToolCall("zz", at: at(31)).closing(at: at(40))
    XCTAssertEqual(earlyEnd.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(30), end: at(39.9))], "an end for a call that never started here ends nothing")

    let onTop = AgentTurnWindows().opening(at: at(10)).startingToolCall(nil, at: at(12)).opening(at: at(100)).endingToolCall(nil, at: at(101)).closing(at: at(140))
    XCTAssertEqual(onTop.windows, [AgentTurnWindows.Window(start: at(100), end: at(140))], "a turn on top drops the call that ran")
    XCTAssertEqual(AgentTurnWindows().startingToolCall(nil, at: at(5)).endingToolCall(nil, at: at(6)), AgentTurnWindows(), "no turn open")
  }

  /// ⟲ Mutants "the machine keeps no tool calls" and "a sub-agent's tool counts": a Claude pane's own `PreToolUse` to `PostToolUse` is a tool call of its turn; a sub-agent's or a
  /// teammate's (its line has an agent id) is not the pane's own, so it is none. A Codex pane keeps no tool call from those signals: its own come from its rollout.
  func testTheMachineKeepsThePanesOwnToolCallsOnly() {
    let subAgent = { (event: SubAgentSignal.Event, seconds: TimeInterval) in
      self.signal(.subAgent(SubAgentSignal(agentID: "agent-1", event: event)), at: seconds)
    }
    let recorded = machine(.claudePersonal, [
      signal(.sessionStarted(.startup), at: 0),
      signal(.promptSubmitted(promptID: "p1", markers: []), at: 10),
      subAgent(.toolStarted(name: "Bash"), 20), subAgent(.toolFinished(name: "Bash"), 21),
      signal(.toolStarted(name: "Bash"), at: 39.2), signal(.toolFinished(name: "Bash"), at: 39.6),
      signal(.turnEnded(TurnEnd(promptID: "p1")), at: 40),
    ])
    XCTAssertEqual(recorded.turnWindows.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(39.2), end: at(39.6))])
    XCTAssertTrue(recorded.turnWindows.isInsideATurn(at(39.5), lag: 2))

    let codex = machine(.codexPersonal, [
      signal(.turnStarted(turnID: "t1"), at: 10), signal(.toolStarted(name: "exec"), at: 39.2), signal(.toolFinished(name: "exec"), at: 39.6),
      signal(.turnEnded(TurnEnd(turnID: "t1")), at: 40),
    ])
    XCTAssertEqual(codex.turnWindows.windows.last?.toolCalls, [])
  }

  /// ⟲ Mutant "a Claude pane takes Codex's records": the machine places a Codex tool call's records inside the turn `task_started` opened, by their call id; outside a turn, none. A
  /// Claude pane takes none.
  func testTheMachinePlacesCodexToolCallsInTheirTurn() {
    var codex = machine(.codexPersonal, [signal(.turnStarted(turnID: "t1"), at: 10)])
    codex = codex.notingCodexToolCall(.started(callID: "call_t3"), at: at(39.2)).notingCodexToolCall(.ended(callID: "call_t3"), at: at(39.6))
    codex = codex.applying(signal(.turnEnded(TurnEnd(turnID: "t1")), at: 40))
    XCTAssertEqual(codex.turnWindows.windows, [AgentTurnWindows.Window(start: at(10), end: at(40), toolCalls: [AgentTurnWindows.ToolCall(start: at(39.2), end: at(39.6))])])

    let outside = codex.notingCodexToolCall(.started(callID: "c2"), at: at(50)).notingCodexToolCall(.ended(callID: "c2"), at: at(51))
    XCTAssertEqual(outside.turnWindows, codex.turnWindows, "no turn open")
    let claude = machine(.claudePersonal, [signal(.promptSubmitted(promptID: "p1", markers: []), at: 10)])
    XCTAssertEqual(claude.notingCodexToolCall(.started(callID: "c"), at: at(12)).turnWindows, claude.turnWindows, "a Claude pane has no rollout")
  }

  /// ⟲ Mutant "a prompt on an open turn joins it": an interrupt writes no `Stop`, so the next prompt comes while the machine still reads the last turn as open. Its window is dropped:
  /// what was born after the interrupt — an idle Notification hook, say — is never placed in a turn. The machine's own open turn is as it was.
  func testAPromptOnATurnWithNoEndDropsThatTurn() {
    let interrupted = machine(.claudePersonal, [
      signal(.sessionStarted(.startup), at: 0),
      signal(.promptSubmitted(promptID: "p1", markers: []), at: 10),
      signal(.toolStarted(name: "Bash"), at: 12),
      signal(.promptSubmitted(promptID: "p2", markers: []), at: 300),
      signal(.turnEnded(TurnEnd(promptID: "p2")), at: 340),
    ])

    XCTAssertEqual(interrupted.turnWindows.windows, [AgentTurnWindows.Window(start: at(300), end: at(340))])
    XCTAssertFalse(interrupted.turnWindows.isInsideATurn(at(100), lag: 15))
  }

  /// ⟲ lane-mark7 item 1, mutant "no CLI named": a machine's windows name its pane's CLI from the start, through every turn, so the scan gives Claude's turns Claude's margin. Windows
  /// no machine recorded name none.
  func testTheWindowsNameTheirPanesCLI() {
    for subscription: Subscription in [.claudePersonal, .codexPersonal] {
      let fresh = AgentInputStateMachine(subscription: subscription, generation: 1)
      XCTAssertEqual(fresh.turnWindows.provider, subscription.provider)
      XCTAssertEqual(fresh.turnWindows.windows, [])
      let turned = machine(subscription, [
        signal(.promptSubmitted(promptID: "p1", markers: []), at: 10), signal(.turnStarted(turnID: "t1"), at: 10),
        signal(.turnEnded(TurnEnd(promptID: "p1", turnID: "t1")), at: 40),
      ])
      XCTAssertEqual(turned.turnWindows.provider, subscription.provider)
      XCTAssertEqual(turned.turnWindows.windows.count, 1, "\(subscription)")
    }
    XCTAssertNil(AgentTurnWindows.none.provider)
  }

  /// ⟲ A Codex turn runs from `task_started` to `task_complete`'s own time, or to its `turn_aborted`. A nested turn's end leaves the window open while the older one runs on.
  func testCodexsTurnsRunFromTaskStartedToTheirEnd() {
    let recorded = machine(.codexPersonal, [
      signal(.turnStarted(turnID: "t1"), at: 10),
      signal(.toolStarted(name: "exec"), at: 12),
      signal(.turnStarted(turnID: "t2"), at: 14),
      signal(.turnEnded(TurnEnd(turnID: "t2")), at: 20),
      signal(.turnEnded(TurnEnd(turnID: "t1")), at: 40),
      signal(.turnStarted(turnID: "t3"), at: 100),
      signal(.turnAborted(turnID: "t3"), at: 120),
    ])

    XCTAssertEqual(recorded.turnWindows.windows, [
      AgentTurnWindows.Window(start: at(10), end: at(40)), AgentTurnWindows.Window(start: at(100), end: at(120)),
    ])
  }
}
