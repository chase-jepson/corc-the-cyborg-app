import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark8 item 2: a direct child of the CLI root, with its subtree, is told by the first of these that fits. git anywhere always holds. Corc's helper, a startup child and the
/// sleep inhibitor are left out. A launch-time member, in any group, lives as long as the CLI. Born inside a tool call of this CLI (the lead's, a sub-agent's or a teammate's): the
/// agent's work. Within a second of one of Corc's own hook stamps: a hook. Inside a turn, up to the margin: the agent's work. Between turns: the CLI's own, not a hook. With no
/// record: the agent's work, as on main.
final class CLIOwnClassificationTests: XCTestCase {
  private let base: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: base + seconds) }
  private func micro(_ seconds: Double) -> UInt64 { UInt64(((base + seconds) * 1_000_000).rounded()) }

  private func entry(_ pid: Int32, parent: Int32 = 700, at seconds: Double, _ name: String) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: micro(seconds), name: name, processGroup: pid)
  }

  private var root: ProcessSnapshotEntry { ProcessSnapshotEntry(pid: 700, parent: 1, startMicroseconds: micro(0), name: "claude.exe", processGroup: 700) }

  private func read(_ children: [ProcessSnapshotEntry], _ turns: AgentTurnWindows) -> (held: [Int32], waited: [Int32], kinds: [CLIOwnKind?]) {
    let tree = [root] + children
    let waited = ProtectedOperationScan.helpersInFlight(in: tree, root: 700, turns: turns)
    return (ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: turns).compactMap(\.pid), waited.compactMap(\.pid), waited.map(\.cliOwn))
  }

  private func turn(_ start: Double, _ end: Double?, calls: [(Double, Double)] = []) -> AgentTurnWindows.Window {
    AgentTurnWindows.Window(start: at(start), end: end.map(at), toolCalls: calls.map { AgentTurnWindows.ToolCall(start: at($0.0), end: at($0.1)) })
  }

  private func agentCall(_ agent: String, _ start: Double, _ end: Double) -> AgentTurnWindows.AgentToolCall {
    AgentTurnWindows.AgentToolCall(agent: agent, call: AgentTurnWindows.ToolCall(start: at(start), end: at(end)))
  }

  // MARK: git's background helpers (lane-mark15 item 1)

  /// ⟲ lane-mark15 item 1 (a), mutant "the scan's walks list git's helpers": the fsmonitor and credential-cache daemons, told by their arguments, are no git work and none of the
  /// agent's: no look holds on one, waits for one, or names one, under the CLI's own or the agent's work, or as a direct child. Real git beside each still holds as git.
  func testGitsBackgroundHelpersAreNeverListed() {
    let turns = AgentTurnWindows([turn(100, 160, calls: [(110, 150)])], provider: .claude)
    func git(_ pid: Int32, parent: Int32, at seconds: Double, _ arguments: [String]) -> ProcessSnapshotEntry {
      ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: micro(seconds), name: "git", processGroup: parent, arguments: arguments)
    }
    let children = [
      entry(721, at: 180, "sh"),  // between turns: the CLI's own
      git(722, parent: 721, at: 180.1, ["/Library/Developer/CommandLineTools/usr/libexec/git-core/git", "fsmonitor--daemon", "run", "--detach"]),
      git(723, parent: 721, at: 180.2, ["git", "status"]),
      entry(731, at: 120, "zsh"),  // inside the agent's call: its work
      git(732, parent: 731, at: 120.1, ["git", "credential-cache--daemon", "/private/tmp/s"]),
      git(733, parent: 731, at: 120.2, ["git", "fetch"]),
      git(741, parent: 700, at: 185, ["git", "fsmonitor--daemon", "run"]),
    ]

    let read = read(children, turns)

    XCTAssertEqual(read.held, [731, 733])
    XCTAssertEqual(read.waited, [721, 723])
  }

  // MARK: Step 4: a tool call of this CLI

  /// ⟲ Mutant "only the pane's own tool calls" (lane-mark7's rule, widened here): a teammate's Bash job, born while the lead is between its turns, and a background sub-agent's job
  /// born in the lead's turn's last 2 s, are the agent's work: held below the mark, and the mark's to stop. A child born between turns outside every call is the CLI's own.
  func testATeammatesOrSubAgentsJobIsTheAgentsWork() {
    let turns = AgentTurnWindows(
      [turn(100, 160)], provider: .claude, agentToolCalls: [agentCall("mate@team", 170, 175), agentCall("sub-1", 156, 158.5)])
    let children = [
      entry(701, at: 172, "zsh"), entry(702, parent: 701, at: 172.01, "node"),  // the teammate's dev server
      entry(703, at: 158.3, "zsh"),  // the sub-agent's job, 1.7 s before the lead's Stop
      entry(704, at: 180, "node"),  // a server the CLI restarted, between turns
    ]

    let read = read(children, turns)

    XCTAssertEqual(read.held, [701, 702, 703])
    XCTAssertEqual(read.waited, [704])
    XCTAssertEqual(read.kinds, [.betweenTurns])
  }

  /// ⟲ Mutant "a tool call wins whatever hook is near": the owner's Stop hook is born with the lead's `Stop` while a background sub-agent's command still runs, and a teammate's idle
  /// hook while the lead's own Bash call runs. Each is a hook of another agent's event: never the agent's work, so the mark never stops it, and the run waits for it. A job the lead's
  /// own call starts just before its `Stop` stays its work: that `Stop` is its own agent's, and comes only after the call's end.
  func testAnotherAgentsHookInsideACallIsAHook() {
    let turns = AgentTurnWindows(
      [turn(100, 160, calls: [(150, 159.4)])], provider: .claude,
      stamps: [AgentTurnWindows.HookStamp(at: at(152), agent: "mate@team", event: .teammateIdle)], agentToolCalls: [agentCall("sub-1", 140, 175)])
    let children = [
      entry(711, at: 159.98, "node"),  // the owner's Stop hook, with the lead's Stop at 160
      entry(712, at: 152.02, "node"),  // the owner's TeammateIdle hook, inside the lead's own call
      entry(713, at: 159.3, "zsh"),  // the lead's own job, 0.7 s before its Stop
    ]

    let read = read(children, turns)

    XCTAssertEqual(read.held, [713])
    XCTAssertEqual(read.waited, [711, 712])
    XCTAssertEqual(read.kinds, [.hook, .hook])
  }

  // MARK: Step 5: Corc's own hook stamps

  /// One hook line as the helper writes it, of `event`, of `agent` (nil: the lead), its helper born at `seconds`.
  private func hookLine(_ event: String, at seconds: Double, agent: String? = nil, extra: [String: Any] = [:]) throws -> ClaudeHookEvent {
    var stdin: [String: Any] = ["hook_event_name": event, "session_id": "s", "transcript_path": "/private/tmp/t.jsonl"]
    if let agent { stdin["agent_id"] = agent }
    stdin.merge(extra) { $1 }
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: "agent-1", generation: 1, at: at(seconds + 0.5),
      born: at(seconds))
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let hook) = reader.read(line: line.dropLast(), now: at(seconds + 1)) else { throw XCTSkip("not a hook line") }
    return hook
  }

  /// ⟲ Mutants "no stamps" and "a stamp list short of one": each event Claude runs the owner's own hooks of, with no tool call around it, stamps Corc's helper's birth. A direct child
  /// born 0.2 s after one, mid-turn and outside every call, is a hook: waited for, never held (a born stamp reaches 0.25 s, lane-mark10 item 1). One born 5 s after it is the turn's
  /// work. `PreToolUse`, `PostToolUse` and
  /// `PermissionRequest` stamp nothing: they come inside the call they are of. A Codex pane notes no Claude stamp.
  func testEachListedEventStampsAHook() throws {
    let events: [(name: String, agent: String?)] = [
      ("Notification", nil), ("PreCompact", nil), ("PostCompact", nil), ("UserPromptSubmit", nil), ("SubagentStop", "sub-1"), ("TeammateIdle", "mate@team"),
      ("StopFailure", "sub-2"), ("SessionStart", nil), ("Stop", "sub-3"), ("SessionEnd", "sub-4"),
    ]
    XCTAssertEqual(Set(events.map(\.name)), ClaudeHookEvent.hookBatchEvents)
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: at(10), kind: .promptSubmitted(promptID: "p1", markers: [])))
    for (index, event) in events.enumerated() {
      machine = machine.notingHookRun(try hookLine(event.name, at: 100 + Double(index) * 20, agent: event.agent))
    }
    for (index, name) in ["PreToolUse", "PostToolUse", "PermissionRequest"].enumerated() {
      machine = machine.notingHookRun(try hookLine(name, at: 400 + Double(index) * 20, extra: ["tool_name": "Bash"]))
    }
    let turns = machine.turnWindows

    for (index, event) in events.enumerated() {
      let stamp = 100 + Double(index) * 20
      let read = read([entry(720, at: stamp + 0.2, "node"), entry(721, at: stamp + 5, "zsh")], turns)
      XCTAssertEqual(read.held, [721], event.name)
      XCTAssertEqual(read.waited, [720], event.name)
      XCTAssertEqual(read.kinds, [.hook], event.name)
    }
    for (index, name) in ["PreToolUse", "PostToolUse", "PermissionRequest"].enumerated() {
      XCTAssertEqual(read([entry(722, at: 400 + Double(index) * 20 + 0.3, "node")], turns).held, [722], name)
    }
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).notingHookRun(try hookLine("Notification", at: 100))
    XCTAssertEqual(codex.turnWindows.stamps, [])
  }

  /// ⟲ Mutant "a stamp is the line's write time": a Notification helper born at 100 writes at 100.5. The owner's Notification hook born with it, 20 ms before, is a hook; with the
  /// write time as the stamp it would be 0.52 s off, still a hook, so the pin is the stamp itself.
  func testAStampIsItsHelpersBirth() throws {
    let machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1).notingHookRun(try hookLine("Notification", at: 100))
    XCTAssertEqual(machine.turnWindows.stamps, [AgentTurnWindows.HookStamp(at: at(100), agent: nil, event: .notification, isBorn: true)])
  }

  // MARK: Steps 6 to 8

  /// ⟲ Step 7 against step 8: between two turns of a pane Corc recorded, a server the CLI restarted is its own, not a hook. Born in a turn stopped with Esc, whose end never came, it
  /// can't be placed: the agent's work, as on main.
  func testBetweenTurnsIsTheCLIsOwnAndAnInterruptedTurnIsWork() {
    let recorded = AgentTurnWindows([turn(100, 160), turn(300, 360)], provider: .claude)
    XCTAssertEqual(read([entry(730, at: 200, "node")], recorded).waited, [730])
    XCTAssertEqual(read([entry(730, at: 200, "node")], recorded).kinds, [.betweenTurns])
    let interrupted = [
      AgentSignal(generation: 1, at: at(100), kind: .promptSubmitted(promptID: "p1", markers: [])),
      AgentSignal(generation: 1, at: at(300), kind: .promptSubmitted(promptID: "p2", markers: [])),
      AgentSignal(generation: 1, at: at(360), kind: .turnEnded(TurnEnd(promptID: "p2"))),
    ].reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1) }.turnWindows
    XCTAssertEqual(read([entry(731, at: 200, "node")], interrupted).held, [731], "an Esc-interrupted turn's dev server")
    XCTAssertEqual(read([entry(731, at: 200, "node")], interrupted).waited, [])
  }

  // MARK: lane-mark8 item 6

  /// ⟲ Mutant "the turn before the hook": with a goal, Codex starts its next turn 7 ms after `task_complete` (C0b2 R5), and runs `notify` after that record, so `notify` is born inside
  /// the next turn's window. It is a hook all the same: the 2 s after a turn's end come first. A command of that turn, inside its own tool call, is the agent's work, and so is one born
  /// in that turn past those 2 s.
  func testCodexNotifyBornInTheNextGoalTurnIsAHook() {
    let machine = [
      AgentSignal(generation: 1, at: at(100), kind: .turnStarted(turnID: "t1")),
      AgentSignal(generation: 1, at: at(160), kind: .turnEnded(TurnEnd(turnID: "t1"))),
      AgentSignal(generation: 1, at: at(160.007), kind: .turnStarted(turnID: "t2", isContinuation: true)),
    ].reduce(AgentInputStateMachine(subscription: .codexPersonal, generation: 1)) { $0.applying($1) }
    XCTAssertEqual(machine.turnWindows.windows, [turn(100, 160), turn(160.007, nil)], "the goal's next turn opens 7 ms after the end")
    // The goal turn's own command, by its rollout records (`notingCodexToolCall`).
    let turns = AgentTurnWindows([turn(100, 160), turn(160.007, nil, calls: [(161, 162)])], provider: .codex)
    let root = ProcessSnapshotEntry(pid: 700, parent: 1, startMicroseconds: micro(0), name: "codex", processGroup: 700)
    let tree = [root, entry(740, at: 160.3, "notify-send"), entry(741, at: 161.5, "zsh"), entry(742, at: 165, "zsh")]

    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: turns).compactMap(\.pid), [741, 742])
    let waited = ProtectedOperationScan.helpersInFlight(in: tree, root: 700, turns: turns)
    XCTAssertEqual(waited.compactMap(\.pid), [740])
    XCTAssertEqual(waited.map(\.cliOwn), [.hook])
  }

  /// ⟲ Mutant "a failed turn ends at its write time": a Claude turn that ends on a `StopFailure` ends where its helper was born, 3 s before its line was written on a loaded Mac. The
  /// owner's StopFailure hook, born with it, is a hook: Corc's own StopFailure run is one of the stamps, and the turn's end is its time.
  func testAStopFailuresOwnHooksAreHooks() throws {
    let failure = try hookLine("StopFailure", at: 100, extra: ["error": "server_error"])
    let late = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: [
        "hook_event_name": "StopFailure", "session_id": "s", "transcript_path": "/private/tmp/t.jsonl", "error": "server_error",
      ]), event: "StopFailure", agent: "agent-1", generation: 1, at: at(103), born: at(100))
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let written) = reader.read(line: late.dropLast(), now: at(104)) else { return XCTFail("not a hook line") }
    XCTAssertEqual(failure.bornAt, written.bornAt)
    let machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: at(10), kind: .promptSubmitted(promptID: "p1", markers: [])))
      .notingHookRun(written).applying(written.signal)
    let turns = machine.turnWindows

    XCTAssertEqual(turns.lastEnd, at(100))
    let read = read([entry(750, at: 99.98, "node"), entry(751, at: 97, "zsh")], turns)
    XCTAssertEqual(read.held, [751])
    XCTAssertEqual(read.waited, [750])
    XCTAssertEqual(read.kinds, [.hook])
  }

  // MARK: The machine keeps every agent's calls

  /// ⟲ Mutant "the machine drops the agents' calls": a sub-agent's `PreToolUse` and `PostToolUse` lines are kept as its call, placed by their helpers' births, and a call still running
  /// when the agent stops ends `toolCallEndMargin` before its stop (lane-mark9 item 1): the owner's SubagentStop hooks, born with Corc's, stay out of it. The pane's own turn keeps none
  /// of them.
  func testTheMachineKeepsEachAgentsToolCalls() {
    let subAgent = { (event: SubAgentSignal.Event, seconds: Double, born: Double) in
      AgentSignal(generation: 1, at: self.at(seconds), kind: .subAgent(SubAgentSignal(agentID: "sub-1", event: event)), bornAt: self.at(born))
    }
    let machine = [
      AgentSignal(generation: 1, at: at(10), kind: .promptSubmitted(promptID: "p1", markers: [])),
      subAgent(.toolStarted(name: "Bash"), 20.5, 20), subAgent(.toolFinished(name: "Bash"), 30.5, 30),
      subAgent(.toolStarted(name: "Bash"), 40.5, 40), subAgent(.stopped, 50.5, 50),
    ].reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { $0.applying($1) }

    XCTAssertEqual(machine.turnWindows.agentToolCalls, [agentCall("sub-1", 20, 30), agentCall("sub-1", 40, 50 - AgentTurnWindows.toolCallEndMargin)])
    XCTAssertEqual(machine.turnWindows.windows.last?.toolCalls, [])
  }
}
