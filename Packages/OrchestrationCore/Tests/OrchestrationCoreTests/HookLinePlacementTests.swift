@testable import AgentSignalsCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark9 (review-mark3's FIX FIRST), through the real path: hook lines as Corc's helper writes them (`ClaudeHookProjection.line`, each with its helper's birth `born` and its
/// write time `at`), read back by the App's reader, folded by `AgentInputStateMachine` as the App's signals service folds them (the hook run noted, then the signal), the windows it
/// keeps, `ChildVerdicts` at 30 s past each birth, then the scan's two lists. Nothing here builds windows or tool calls by hand.
final class HookLinePlacementTests: XCTestCase {
  private let base: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: base + seconds) }
  private func micro(_ seconds: Double) -> UInt64 { UInt64(((base + seconds) * 1_000_000).rounded()) }

  // MARK: Support

  /// A direct child of the CLI (or one under `parent`), born at `seconds`, leading a group of its own as Claude 2.1.318 starts every hook and every Bash-tool shell.
  private func entry(_ pid: Int32, parent: Int32 = 700, at seconds: Double, _ name: String) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: micro(seconds), name: name, processGroup: parent == 700 ? pid : parent)
  }

  /// The CLI, born at `seconds` (0: long before any birth below is in its first 15 s).
  private func root(_ name: String = "claude.exe", at seconds: Double = 0) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: 700, parent: 1, startMicroseconds: micro(seconds), name: name, processGroup: 700)
  }

  /// One Claude hook line: its helper born at `seconds`, its line written `lag` later (50 ms; headed-mark2 M5 measured 12 ms), read back 50 ms after that.
  private func line(_ stdin: [String: Any], at seconds: Double, isBorn: Bool = true, lag: Double = 0.05) throws -> ClaudeHookEvent {
    var fields: [String: Any] = ["session_id": "s", "transcript_path": "/private/tmp/t.jsonl"]
    fields.merge(stdin) { $1 }
    let event = fields["hook_event_name"] as? String ?? ""
    let data = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: fields), event: event, agent: "agent-1", generation: 1, at: at(seconds + lag), born: isBorn ? at(seconds) : nil)
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let hook) = reader.read(line: data.dropLast(), now: at(seconds + lag + 0.05)) else { throw XCTSkip("not a hook line") }
    XCTAssertEqual(hook.bornAt, isBorn ? at(seconds) : nil, "the line keeps its helper's birth")
    return hook
  }

  /// The pane's windows after `lines`, each folded as `AgentPaneSignals` folds a hook line.
  private func claudeTurns(_ lines: [(stdin: [String: Any], seconds: Double)], isBorn: Bool = true, lag: Double = 0.05) throws -> AgentTurnWindows {
    try lines.reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { machine, next in
      let hook = try line(next.stdin, at: next.seconds, isBorn: isBorn, lag: lag)
      return machine.notingHookRun(hook).applying(hook.signal)
    }.turnWindows
  }

  /// The scan as the App's look makes it at `now`: each child's verdict fixed (30 s or more past its birth), then the background processes and what the run waits for.
  private func read(
    _ children: [ProcessSnapshotEntry], _ turns: AgentTurnWindows, now: Double, root: ProcessSnapshotEntry? = nil
  ) -> (held: [Int32], waited: [Int32], kinds: [CLIOwnKind?]) {
    let root = root ?? self.root()
    let tree = [root] + children
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(now))
    XCTAssertEqual(verdicts.count, children.filter { $0.parent == 700 }.count, "every child settled")
    let held = ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: turns, verdicts: verdicts).compactMap(\.pid)
    let waited = ProtectedOperationScan.helpersInFlight(in: tree, root: 700, turns: turns, verdicts: verdicts)
    return (held, waited.compactMap(\.pid), waited.map(\.cliOwn))
  }

  private func prompt(_ id: String = "p1") -> [String: Any] { ["hook_event_name": "UserPromptSubmit", "prompt_id": id, "prompt": "fix it"] }

  private func stop(_ id: String = "p1") -> [String: Any] {
    ["hook_event_name": "Stop", "prompt_id": id, "last_assistant_message": "Done.", "background_tasks": [], "stop_hook_active": false]
  }

  private func tool(_ event: String, _ name: String, _ id: String?) -> [String: Any] {
    var stdin: [String: Any] = ["hook_event_name": event, "tool_name": name, "tool_input": ["command": "x"], "prompt_id": "p1"]
    if let id { stdin["tool_use_id"] = id }
    return stdin
  }

  private let start: (stdin: [String: Any], seconds: Double) = (["hook_event_name": "SessionStart", "source": "startup"], 0)

  // MARK: Item 1: a denied or failed tool call never turns the agent's job into the CLI's own (review-mark3 F1)

  /// A turn 10..40 with a `Write` denied at 20 (a `PreToolUse` with no `PostToolUse`: a PreToolUse hook's deny, the owner's "No", the classifier's), then the agent's background
  /// `Bash` 38.3..38.5, a one-line reply, `Stop` at 40. `withIDs`: the lines carry `tool_use_id`, as Claude's always do; without, they pair by count, as an older helper's.
  private func deniedTurn(withIDs: Bool) throws -> AgentTurnWindows {
    try claudeTurns([
      start, (prompt(), 10), (tool("PreToolUse", "Write", withIDs ? "toolu_W" : nil), 20), (tool("PreToolUse", "Bash", withIDs ? "toolu_B" : nil), 38.3),
      (tool("PostToolUse", "Bash", withIDs ? "toolu_B" : nil), 38.5), (stop(), 40),
    ])
  }

  /// ⟲ review-mark3 P1, mutants "a call with no end is dropped at Stop" and "Claude pairs by count". The agent's job (zsh → node) born inside its own Bash call 1.6 s before `Stop`,
  /// after a denied call, is its work: held below the mark, named, the mark's to stop from its begin list. Never the CLI's own: as built before, it was step 7, never named, ended
  /// with the old CLI at retire.
  func testAJobInItsOwnCallAfterADeniedCallStaysTheAgentsWork() throws {
    for withIDs in [true, false] {
      let turns = try deniedTurn(withIDs: withIDs)
      let note = "ids: \(withIDs); windows: \(turns.windows)"
      let read = read([entry(740, at: 38.4, "zsh"), entry(741, parent: 740, at: 38.45, "node")], turns, now: 70)
      XCTAssertEqual(read.held, [740, 741], note)
      XCTAssertEqual(read.waited, [], note)
      XCTAssertEqual(read.kinds, [], note)
    }
  }

  /// ⟲ review-mark3 P1b: the same job born 0.7 s before `Stop`, in the last second, is still the agent's work: the denied call runs to the turn's end, and the agent's own `Stop`
  /// comes after its calls. As built before, it read as a hook: a 5-minute wait, then a rollback, the overnight run's stall.
  func testTheSameJobInTheLastSecondIsWorkNotAHook() throws {
    let read = read([entry(742, at: 39.3, "zsh")], try deniedTurn(withIDs: true), now: 70)
    XCTAssertEqual(read.held, [742])
    XCTAssertEqual(read.kinds, [])
  }

  /// ⟲ Mutant "a failure line ends the call": a `Bash` that fails fires `PostToolUseFailure`, an event Corc's helper doesn't register (fed here all the same, as an unknown event: it
  /// ends nothing). The call runs to the turn's end: a job born after it, outside any other call and any stamp's reach, is the agent's work.
  func testAFailedCallRunsToTheTurnsEnd() throws {
    var failure = tool("PostToolUseFailure", "Bash", "toolu_F")
    failure["error"] = "exit 1"
    let turns = try claudeTurns([start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_F"), 20), (failure, 21), (stop(), 40)])
    XCTAssertEqual(turns.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(20), end: at(40 - AgentTurnWindows.toolCallEndMargin))])

    let read = read([entry(743, at: 30, "zsh")], turns, now: 70)
    XCTAssertEqual(read.held, [743])
    XCTAssertEqual(read.waited, [])
  }

  /// ⟲ The backstop, mutant "the margin is the CLI's own": a birth inside a closed turn that no call and no stamp places is the agent's work, to the turn's very end: 1.5 s before
  /// `Stop`, outside every call (the turn ran none). Only one born after the end's stamp reach, before the next turn, is the CLI's own between turns: 1.5 s after `Stop`. The owner's
  /// Stop hook, born with Corc's 20 ms before its line, is a hook.
  func testABirthInATurnIsWorkToItsEndAndBetweenTurnsOnlyAfterItsReach() throws {
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40), (prompt("p2"), 100), (stop("p2"), 130)])

    let read = read([entry(744, at: 38.5, "node"), entry(745, at: 41.5, "node"), entry(746, at: 39.98, "node")], turns, now: 90)

    XCTAssertEqual(read.held, [744])
    XCTAssertEqual(read.waited, [745, 746])
    XCTAssertEqual(read.kinds, [.betweenTurns, .hook])
  }

  // MARK: Item 2: what the CLI starts between turns holds, never ends (review-mark3 F3)

  /// ⟲ Mutant "an unstamped hook is work": the owner's hooks that Corc has no stamp for, between two turns. One on `TaskCompleted`, an event Corc's helper doesn't register (fed as
  /// an unknown event: it stamps nothing), born at 70; one on Claude's idle Notification, about 60 s after the turn, whose Corc line was lost, born at 100; and a server the CLI
  /// restarted at 150. Each is the CLI's own between turns: never held as the agent's work, so never in a begin list; the run waits for it (`helpersInFlight`), and holds it as a hook
  /// (SessionRotation's `BetweenTurnsWaitTests`). None is of the Stop phase: Claude types into its prompt meanwhile, so the handoff request may go.
  func testAnUnstampedHookBetweenTurnsIsTheCLIsOwnAndHeld() throws {
    let unregistered: [String: Any] = ["hook_event_name": "TaskCompleted", "task_id": "t1"]
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40), (unregistered, 70), (prompt("p2"), 200), (stop("p2"), 230)])
    let children = [entry(750, at: 70.01, "node"), entry(751, at: 100, "osascript"), entry(752, at: 150, "node")]

    let read = read(children, turns, now: 260)

    XCTAssertEqual(read.held, [])
    XCTAssertEqual(read.waited, [750, 751, 752])
    XCTAssertEqual(read.kinds, [.betweenTurns, .betweenTurns, .betweenTurns])
    let tree = [root()] + children
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(260))
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: tree, root: 700, turns: turns, verdicts: verdicts), [])
  }

  // MARK: Item 3: the agent's own Notification or prompt hook inside its own call is a hook (review-mark3 F2)

  /// A turn 10..40: the lead's `Bash` from 20 waits on a permission prompt; Claude's `Notification` (permission_prompt) at 26, Corc's helper and the owner's Notification hook in
  /// one batch; the owner says yes; `PostToolUse` at 35; `Stop` at 40.
  private func promptedTurn() throws -> AgentTurnWindows {
    try claudeTurns([
      start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_P"), 20),
      (["hook_event_name": "Notification", "notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"], 26),
      (tool("PostToolUse", "Bash", "toolu_P"), 35), (stop(), 40),
    ])
  }

  /// ⟲ review-mark3 P2, mutant "the agent's own stamp loses to its own call": the owner's Notification hook (an `osascript` dialog), born with Corc's 10 ms before it, inside the
  /// lead's own pending call, is a hook: waited for, never held as the agent's work, so never in a begin list.
  func testTheOwnersNotificationHookInsideTheLeadsCallIsAHook() throws {
    let read = read([entry(760, at: 25.99, "osascript")], try promptedTurn(), now: 70)
    XCTAssertEqual(read.held, [], "the owner's Notification hook held as the agent's work")
    XCTAssertEqual(read.waited, [760])
    XCTAssertEqual(read.kinds, [.hook])
  }

  /// ⟲ Mutant "every stamp near a call is a hook": the agent's own Bash job inside its own call, with no stamp near it (it runs once the owner said yes, 4 s after the Notification),
  /// stays its work: held, never waited for. So does one born just as its call started.
  func testTheAgentsOwnJobInItsOwnCallWithNoStampNearStaysWork() throws {
    let read = read([entry(761, at: 30, "zsh"), entry(762, at: 20.05, "zsh")], try promptedTurn(), now: 70)
    XCTAssertEqual(read.held, [761, 762])
    XCTAssertEqual(read.waited, [])
  }

  /// ⟲ The same for a prompt the owner queued mid-turn: Claude fires its `UserPromptSubmit` at once, with the running turn's prompt id, and the App folds it into that turn
  /// (`midTurnPrompt`). The owner's prompt hook, born with Corc's while the lead's own call runs, is a hook. Only the agent's own end lets its call win: its own job born 0.5 s before
  /// `Stop`, inside a call, stays work.
  func testTheOwnersPromptHookForAQueuedPromptIsAHook() throws {
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    let lines: [(stdin: [String: Any], seconds: Double)] = [
      start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_Q"), 20), (prompt(), 28), (tool("PostToolUse", "Bash", "toolu_Q"), 33),
      (tool("PreToolUse", "Bash", "toolu_R"), 39.4), (tool("PostToolUse", "Bash", "toolu_R"), 39.6), (stop(), 40),
    ]
    for (index, next) in lines.enumerated() {
      let hook = try line(next.stdin, at: next.seconds)
      // The queued prompt's line, as `ClaudePromptTurns` reads it: the running turn's own id, so it folds into that turn.
      let signal = index == 3 ? hook.signal.with(kind: .midTurnPrompt(promptID: "p1", markers: [], isAutomatic: false)) : hook.signal
      machine = machine.notingHookRun(hook).applying(signal)
    }
    let turns = machine.turnWindows
    XCTAssertEqual(turns.windows.count, 1, "the queued prompt joined the turn: \(turns.windows)")

    let read = read([entry(763, at: 27.995, "node"), entry(764, at: 39.5, "zsh")], turns, now: 80)
    XCTAssertEqual(read.held, [764])
    XCTAssertEqual(read.waited, [763])
    XCTAssertEqual(read.kinds, [.hook])
  }

  // MARK: lane-mark10 item 1: the run_in_background timeline, and a born stamp's tight reach (headed-mark2 M7)

  /// headed-mark2 M7's turn, to the millisecond: the prompt, then the agent's `Bash` with `run_in_background` (`PreToolUse` born 29.555, `PostToolUse` born 30.025), its one-line
  /// reply, `Stop` born 31.731.
  private func m7Turn(isBorn: Bool = true) throws -> AgentTurnWindows {
    try claudeTurns(
      [start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_M7"), 29.555), (tool("PostToolUse", "Bash", "toolu_M7"), 30.025), (stop(), 31.731)], isBorn: isBorn)
  }

  /// ⟲ The live kill on f8089200, mutant "the turn's last seconds are between turns": the wrapper zsh, born 5 ms AFTER its call's `PostToolUse` (outside every call), and its sleep,
  /// 1.7 s before `Stop`. The job is the agent's work by its turn: held below the mark, so the mark's begin list holds it; never waited for as the CLI's own.
  func testTheM7JobBornJustAfterItsCallIsWork() throws {
    let turns = try m7Turn()
    XCTAssertEqual(turns.windows.last?.toolCalls, [AgentTurnWindows.ToolCall(start: at(29.555), end: at(30.025))])
    XCTAssertEqual(turns.windows.last?.isEndBorn, true)

    let read = read([entry(780, at: 30.03, "zsh"), entry(781, parent: 780, at: 30.035, "sleep")], turns, now: 70)

    XCTAssertEqual(read.held, [780, 781])
    XCTAssertEqual(read.waited, [])
  }

  /// ⟲ review-mark3 round 4 P4, a tracked copy (lane-mark11 item 4): headed-mark2 M7's live timeline to the millisecond, each line written 12 ms after its helper's birth as headed-mark2
  /// M5 measured: `UserPromptSubmit` 20.0, `PreToolUse` 29.555, `PostToolUse` 30.025, the wrapper `zsh` born 30.03 with `sleep` under it, `Stop` 31.731. The job is the agent's work:
  /// held, never waited for, of no Stop phase.
  func testP4TheLiveM7JobIsTheAgentsWork() throws {
    let call: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": "sleep 200", "run_in_background": true], "prompt_id": "p1", "tool_use_id": "toolu_M7"]
    let turns = try claudeTurns(
      [
        start, (prompt(), 20), (call.merging(["hook_event_name": "PreToolUse"]) { $1 }, 29.555), (call.merging(["hook_event_name": "PostToolUse"]) { $1 }, 30.025),
        (stop(), 31.731),
      ], lag: 0.012)
    let job = [entry(746, at: 30.03, "zsh"), entry(747, parent: 746, at: 30.04, "sleep")]

    let read = read(job, turns, now: 75)

    XCTAssertEqual(read.held, [746, 747])
    XCTAssertEqual(read.waited, [])
    XCTAssertEqual(stopPhase(job, turns, now: 75), [])
  }

  /// ⟲ lane-mark11 item 4 (review-mark3 round 4 part 4), mutant "the startup grace is 15 s whatever ran": the same timelines with a CLI born recently, so every birth below is in its
  /// first 15 s and the startup rule is read, not skipped. The CLI born at 0, `SessionStart` at 0.5, the prompt at 1; the M7 call (`PreToolUse` 9.555, `PostToolUse` 10.025), its
  /// shell born 10.03, `Stop` 11.731; the owner's Stop hook 20 ms before Corc's; a job 0.4 s before `Stop`; and an MCP server at 0.7, before the prompt. The shell is the agent's
  /// work (inside its call's reach), the hook is a hook of the Stop phase, and the server is a startup child. Since lane-mark13 item 8a the job is one too: in the CLI's first 15 s,
  /// in no tool call and at no turn's end, it is part of the CLI's start, as on main (before, lane-mark11 held it as the agent's work).
  func testTheSameTimelinesUnderARootBornRecently() throws {
    let call: [String: Any] = ["tool_name": "Bash", "tool_input": ["command": "sleep 200", "run_in_background": true], "prompt_id": "p1", "tool_use_id": "toolu_M7"]
    let turns = try claudeTurns([
      (start.stdin, 0.5), (prompt(), 1), (call.merging(["hook_event_name": "PreToolUse"]) { $1 }, 9.555), (call.merging(["hook_event_name": "PostToolUse"]) { $1 }, 10.025),
      (stop(), 11.731),
    ])
    let children = [
      entry(820, at: 10.03, "zsh"), entry(821, parent: 820, at: 10.035, "sleep"), entry(822, at: 11.711, "Python"), entry(823, at: 11.331, "node"), entry(824, at: 0.7, "node"),
    ]
    XCTAssertLessThan(11.711, ProtectedOperationScan.startupGrace, "every birth is in the CLI's first 15 s")

    let read = read(children, turns, now: 60, root: root(at: 0))

    XCTAssertEqual(read.held, [820, 821])
    XCTAssertEqual(read.waited, [822])
    XCTAssertEqual(read.kinds, [.hook])
    let tree = [root(at: 0)] + children
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(60))
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: tree, root: 700, turns: turns, verdicts: verdicts).compactMap(\.pid), [822])
  }

  /// ⟲ Mutant "a born stamp reaches a second": with the helper's birth on its line, `Stop`'s stamp reaches 0.25 s. A job born 0.4 s before `Stop.born`, outside every call, is the
  /// agent's work, never a hook that stalls the rotation. The owner's Stop hook, born 20 ms before Corc's helper, is a hook; so is one born 0.2 s after it.
  func testABornStopStampReachesAQuarterSecond() throws {
    let turns = try m7Turn()
    let read = read([entry(782, at: 31.331, "node"), entry(783, at: 31.711, "node"), entry(784, at: 31.931, "osascript")], turns, now: 70)
    XCTAssertEqual(read.held, [782], "the job 0.4 s before Stop")
    XCTAssertEqual(read.waited, [783, 784])
    XCTAssertEqual(read.kinds, [.hook, .hook])
    XCTAssertEqual(AgentTurnWindows.claudeHookReach, AgentTurnWindows.HookReach(before: 1, after: 1, bornBefore: 0.25, bornAfter: 0.25))
  }

  /// ⟲ The same for a stamp of any other event: the owner's Notification hook (idle_prompt, between turns), born 0.1 s after Corc's helper, is a hook. One born 0.4 s after it is no
  /// hook, but the CLI's own between turns: held all the same, never ended.
  func testABornNotificationStampReachesAQuarterSecond() throws {
    let idle: [String: Any] = ["hook_event_name": "Notification", "notification_type": "idle_prompt", "message": "Claude is waiting for your input"]
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40), (idle, 100), (prompt("p2"), 200), (stop("p2"), 230)])
    let read = read([entry(785, at: 100.1, "osascript"), entry(786, at: 100.4, "node")], turns, now: 260)
    XCTAssertEqual(read.held, [])
    XCTAssertEqual(read.waited, [785, 786])
    XCTAssertEqual(read.kinds, [.hook, .betweenTurns])
  }

  /// ⟲ Mutant "every stamp reaches a quarter second": an older helper's lines, with no birth, are timed by when they were written, and keep a second either side. The same job 0.4 s
  /// before `Stop` is a hook there, the stall side, and the M7 job 1.7 s before it is still work.
  func testAStampWithNoBirthKeepsASecond() throws {
    let turns = try m7Turn(isBorn: false)
    XCTAssertEqual(turns.windows.last?.isEndBorn, false)
    let read = read([entry(787, at: 31.381, "node"), entry(788, at: 30.08, "zsh")], turns, now: 70)
    XCTAssertEqual(read.held, [788])
    XCTAssertEqual(read.waited, [787])
    XCTAssertEqual(read.kinds, [.hook])
  }

  // MARK: lane-mark10 item 2: a fresh session's kickoff Stop hook (headed-mark2 M1b, M7)

  /// ⟲ Mutant "a startup child is never seen": a fresh session (its CLI born at 0) gets its kickoff as its first prompt at once: `SessionStart` at 0.5, the kickoff's
  /// `UserPromptSubmit` at 1, its `Stop` at 2.4. The owner's Stop hook, born with Corc's helper 10 ms before it, is inside the CLI's 15 s startup grace, and was read as a startup
  /// child: never in the Stop phase, so Rotate Now typed into it, and Continue's wait never timed it. It is a hook: in the Stop phase, waited for, never held as work. An MCP server
  /// born beside `SessionStart` is still a startup child: never waited for.
  func testAKickoffTurnsStopHookInTheStartupGraceIsAHook() throws {
    let kickoff: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"]
    let turns = try claudeTurns([(start.stdin, 0.5), (kickoff, 1), (stop("kick"), 2.4)])
    let children = [entry(790, at: 2.39, "Python"), entry(791, at: 0.6, "node")]
    let tree = [root()] + children
    XCTAssertLessThan(2.39, ProtectedOperationScan.startupGrace, "inside the startup grace")

    let read = read(children, turns, now: 40)
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(40))

    XCTAssertEqual(read.held, [])
    XCTAssertEqual(read.waited, [790])
    XCTAssertEqual(read.kinds, [.hook])
    XCTAssertEqual(ProtectedOperationScan.stopPhase(in: tree, root: 700, turns: turns, verdicts: verdicts).compactMap(\.pid), [790])
  }

  // MARK: lane-mark11 item 1: the startup grace ends at the session's first turn (review-mark3 R4-1, R4-2)

  /// What the Stop phase lists at `now`, as the App's look reads it.
  private func stopPhase(_ children: [ProcessSnapshotEntry], _ turns: AgentTurnWindows, now: Double, launchTime: LaunchTimeProcesses = LaunchTimeProcesses()) -> [Int32] {
    let tree = [root()] + children
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(now))
    return ProtectedOperationScan.stopPhase(in: tree, root: 700, turns: turns, launchTime: launchTime, verdicts: verdicts).compactMap(\.pid)
  }

  /// A fresh session (its CLI born at 0): `SessionStart` at 0.5, its kickoff typed at once (`UserPromptSubmit` 1.5), its reply's `Stop` at 2.38; Continue goes in at 4.0, the agent
  /// restarts its dev server in a background `Bash` call (`PreToolUse` 6.0, `PostToolUse` 6.1), `Stop` at 9.0.
  private func freshSessionsContinueTurn() throws -> AgentTurnWindows {
    let kickoff: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"]
    return try claudeTurns([
      (start.stdin, 0.5), (kickoff, 1.5), (stop("kick"), 2.38), (prompt("p2"), 4.0), (tool("PreToolUse", "Bash", "toolu_D"), 6.0), (tool("PostToolUse", "Bash", "toolu_D"), 6.1),
      (stop("p2"), 9.0),
    ])
  }

  /// ⟲ review-mark3 P7 (a kill that predates), mutant "the startup grace is 15 s whatever ran": the dev server the agent restarts in a fresh session's Continue turn, born 6.05 s
  /// after its CLI (zsh → node), is the agent's work: held below the mark and named, so the next retire stops it only from a begin list at the mark. As a startup child it was never
  /// held or named, and the next rotation's retire ended it.
  func testAJobInAFreshSessionsFirstFifteenSecondsIsTheAgentsWork() throws {
    let turns = try freshSessionsContinueTurn()
    XCTAssertEqual(turns.firstActivity, at(1.5), "the kickoff's prompt is the session's first turn activity")
    XCTAssertLessThan(6.05, ProtectedOperationScan.startupGrace, "inside the CLI's first 15 s")

    let read = read([entry(770, at: 6.05, "zsh"), entry(771, parent: 770, at: 6.06, "node")], turns, now: 40)

    XCTAssertEqual(read.held, [770, 771])
    XCTAssertEqual(read.waited, [])
  }

  /// ⟲ review-mark3 P6, mutant "the startup grace is 15 s whatever ran": the same fresh session, the owner's 330 s Stop hook born 20 ms after its kickoff's `Stop`. It is the CLI's own
  /// hook, of the Stop phase: Rotate Now waits before it types, and Continue holds with its words.
  func testAFreshSessionsKickoffStopHookIsOfTheStopPhase() throws {
    let turns = try freshSessionsContinueTurn()
    let hook = [entry(760, at: 2.40, "Python")]

    let read = read(hook, turns, now: 40)

    XCTAssertEqual(read.held, [])
    XCTAssertEqual(read.waited, [760])
    XCTAssertEqual(read.kinds, [.hook])
    let kickoffOnly = try claudeTurns([(start.stdin, 0.5), (["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "go"], 1.5), (stop("kick"), 2.38)])
    XCTAssertEqual(stopPhase(hook, kickoffOnly, now: 40), [760])
  }

  // MARK: lane-mark13 item 8a: a startup child is told by its tool calls and its ends, never by the first prompt (headed-mark4)

  /// A fresh session as headed-mark4's gen 2 ran (Claude 2.1.318): its CLI born at 0, `SessionStart` at 0.3, the kickoff's `UserPromptSubmit` helper born at `kick`, the kickoff
  /// turn's `Stop` at `kick` + 2.5.
  private func freshSession(kick: Double) throws -> AgentTurnWindows {
    let kickoff: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"]
    return try claudeTurns([(start.stdin, 0.3), (kickoff, kick), (stop("kick"), kick + 2.5)])
  }

  /// ⟲ lane-mark13 item 8a (headed-mark4, a stall in every rotated session with an MCP server), mutant "the startup ends at the first activity, less its reach": the fresh session's
  /// MCP launcher (`npm exec chrome-devtools-mcp`, comm `node`) is born 0.159, 0.182 and 0.152 s before its kickoff prompt's helper, as measured live. It is a startup child, as on
  /// main: no list holds or waits for it, so the launch never waits and Continue never holds. Before, it was the prompt's hook: the launch waited 5 minutes, rolled back, and held
  /// until Rotate Anyway; Continue waited with "Your CLI is still running node." Its controls: one born 0.1 s after the prompt's helper (the kickoff typed before the launcher, a
  /// race) and one born before `SessionStart` are startup children too, never the agent's work.
  func testAFreshSessionsMCPLauncherIsAStartupChild() throws {
    for before in [0.159, 0.182, 0.152] {
      let turns = try freshSession(kick: 0.56)
      let launcher = entry(830, at: 0.56 - before, "node")
      let server = entry(831, parent: 830, at: 0.9, "node")
      let read = read([launcher, server], turns, now: 40)
      XCTAssertEqual(read.held, [], "the launcher born \(before) s before the kickoff's helper is the agent's work")
      XCTAssertEqual(read.waited, [], "the launcher born \(before) s before the kickoff's helper holds the launch")
      XCTAssertEqual(stopPhase([launcher, server], turns, now: 40), [], "Continue holds on the launcher born \(before) s before")
    }
    let turns = try freshSession(kick: 0.56)
    let late = read([entry(832, at: 0.66, "node"), entry(833, at: 0.1, "node")], turns, now: 40)
    XCTAssertEqual(late.held, [], "a launcher born just after the kickoff's prompt is the agent's work")
    XCTAssertEqual(late.waited, [])
  }

  /// ⟲ review-mark3 R4-2 under 8a, mutant "a startup child is anything in the first 15 s": the fresh session's kickoff Stop hook born 10 ms before Corc's Stop helper is a hook of
  /// the Stop phase: the launch waits for it, and so does Continue.
  func testAKickoffStopHookJustBeforeItsStopIsAHook() throws {
    let turns = try freshSession(kick: 0.56)
    let hook = entry(834, at: 0.56 + 2.5 - 0.01, "Python")
    let read = read([hook], turns, now: 40)
    XCTAssertEqual(read.held, [])
    XCTAssertEqual(read.waited, [834])
    XCTAssertEqual(read.kinds, [.hook])
    XCTAssertEqual(stopPhase([hook], turns, now: 40), [834])
  }

  /// ⟲ headed-mark4 Q8, the premise of reverting lane-mark12 item 11: Claude runs `UserPromptSubmit` hooks in line. The first prompt's 90 s hook, born 4.497 s after its CLI with
  /// Corc's helper at 4.5, is a startup child: no list holds, waits for or names it, and nothing ends it. Its own turn stays open until it ends (`Stop` at 94.6), so no rotation
  /// reaches a safe point over it: Rotate Now reads "Rotating when the agent pauses." until then.
  func testAFirstPromptsHookIsAStartupChildAndHoldsItsOwnTurn() throws {
    let open = try claudeTurns([(start.stdin, 0.3), (prompt(), 4.5)])
    let hook = entry(835, at: 4.497, "Python")
    let during = read([hook], open, now: 40)
    XCTAssertEqual(during.held, [])
    XCTAssertEqual(during.waited, [])
    XCTAssertTrue(open.isOpen, "the first prompt's turn ended while its hook ran")
    let ended = try claudeTurns([(start.stdin, 0.3), (prompt(), 4.5), (stop(), 94.6)])
    XCTAssertEqual(stopPhase([hook], ended, now: 120), [], "a first prompt's hook is in the Stop phase")
  }

  /// ⟲ headed-mark4 Q3 (corc's FIX on 8a), mutant "a call ends at its PostToolUse": the agent's `run_in_background` Bash call in a session's first 15 s (`PreToolUse` 8.9,
  /// `PostToolUse` born 9.0, after a first prompt at 2): Claude starts its shell a few ms after the call's `PostToolUse`. Born 0.005, 0.08 or 0.2 s after it, 9 s after the CLI,
  /// it is the agent's work: held below the mark, named, and stopped at the mark. As a startup child it was never named, and retire ended it (R4-1 again).
  func testABackgroundShellJustAfterItsCallsEndIsTheAgentsWork() throws {
    let turns = try claudeTurns([
      (start.stdin, 0.3), (prompt(), 2.0), (tool("PreToolUse", "Bash", "toolu_Q3"), 8.9), (tool("PostToolUse", "Bash", "toolu_Q3"), 9.0), (stop(), 12.0),
    ])
    for after in [0.005, 0.08, 0.2] {
      let shell = entry(840, at: 9.0 + after, "zsh")
      let sleep = entry(841, parent: 840, at: 9.0 + after + 0.01, "sleep")
      let read = read([shell, sleep], turns, now: 40)
      XCTAssertEqual(read.held, [840, 841], "a background shell born \(after) s after its call's PostToolUse")
      XCTAssertEqual(read.waited, [])
      let tree = [root(), shell, sleep]
      let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(40))
      let named = ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: turns, verdicts: verdicts)
      XCTAssertTrue(named.allSatisfy(\.isStoppedAtTheMark), "the mark would not stop it")
    }
    // A call's reach never goes into its turn's end: a hook born just before the `Stop` after a late `PostToolUse` is still a hook.
    let late = try claudeTurns([
      (start.stdin, 0.3), (prompt(), 2.0), (tool("PreToolUse", "Bash", "toolu_L"), 8.9), (tool("PostToolUse", "Bash", "toolu_L"), 9.0), (stop(), 9.1),
    ])
    XCTAssertEqual(read([entry(842, at: 9.09, "Python")], late, now: 40).waited, [842], "the call's reach took the Stop hook")
  }

  /// ⟲ lane-mark13 8b (headed-mark4: Rotate Anyway ended a misread MCP launcher at its click), mutant "every Stop-phase hook is the end's own": a short turn (prompt 20.0, `Stop`
  /// 21.0). The owner's prompt hook born with Corc's prompt helper still runs, inside the Stop phase's 2 s, and so does a Stop hook born with Corc's Stop helper. Both are of the
  /// Stop phase (the request and Continue wait for them), but only the Stop hook is of that end's own batch, which alone Rotate Anyway may end at its click.
  func testOnlyTheEndsOwnBatchIsMarkedAsTheTurnsEndHook() throws {
    let turns = try claudeTurns([start, (prompt(), 20.0), (stop(), 21.0)])
    let promptHook = entry(850, at: 19.99, "node")
    let stopHook = entry(851, at: 20.99, "Python")
    let tree = [root(), promptHook, stopHook]
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(60))
    let phase = ProtectedOperationScan.stopPhase(in: tree, root: 700, turns: turns, verdicts: verdicts)
    XCTAssertEqual(phase.compactMap(\.pid), [850, 851])
    XCTAssertEqual(phase.filter(\.isTurnEndHook).compactMap(\.pid), [851])
  }

  /// ⟲ review-mark4 P2a under 8a (item 2 falls out of it), mutant "the startup ends at the first activity, less its reach": Codex starts its MCP servers as its first turn starts. A
  /// server born 0.3 s before the kickoff's `task_started` is in no call and at no turn's end: a startup child, held by nothing. Its control, born 0.6 s before, is one too.
  func testACodexServerAtItsFirstTurnsStartIsAStartupChild() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let first = t0.addingTimeInterval(0.74)
    let turns = AgentTurnWindows([AgentTurnWindows.Window(start: first, end: nil)], provider: .codex)
    func micros(_ date: Date) -> UInt64 { UInt64((date.timeIntervalSince1970 * 1_000_000).rounded()) }
    let root = ProcessSnapshotEntry(pid: 100, parent: 1, startMicroseconds: micros(t0), name: "codex")
    let server = ProcessSnapshotEntry(pid: 101, parent: 100, startMicroseconds: micros(first.addingTimeInterval(-0.3)), name: "node")
    let early = ProcessSnapshotEntry(pid: 102, parent: 100, startMicroseconds: micros(first.addingTimeInterval(-0.6)), name: "node")
    let late = ProcessSnapshotEntry(pid: 103, parent: 100, startMicroseconds: micros(first.addingTimeInterval(0.5)), name: "node")
    let tree = [root, server, early, late]
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: tree, root: 100, turns: turns).map(\.pid), [], "a Codex server at its first turn's start holds")
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: tree, root: 100, turns: turns).map(\.pid), [], "a Codex server at its first turn's start is work")
  }

  /// ⟲ Mutant "the launch-time set's close ends the startup": a pane no machine recorded (`none`) has no calls and no ends: what its CLI starts in its first 15 s is its start,
  /// whenever its launch-time set closed. After that, it is the agent's work, as where Corc has no record.
  func testAPaneWithNoRecordKeepsItsFifteenSeconds() {
    let before = entry(768, at: 3, "node")
    let inGrace = entry(769, at: 6, "node")
    let after = entry(770, at: 16, "node")
    let tree = [root(), before, inGrace, after]
    let closed = LaunchTimeProcesses().noting([root()], root: 700, hasTurnActivity: true, at: at(5))

    let held = ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: .none, launchTime: closed).compactMap(\.pid)

    XCTAssertEqual(held, [770])
  }

  // MARK: lane-mark10 item 6, lane-mark12 item 2: an orphan keeps the class of the tree it came from (headed-mark2, the nested claude's hook)

  private func identity(_ pid: Int32, at seconds: Double) -> ProcessStartIdentity {
    ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: micro(seconds))
  }

  /// ⟲ Mutant "an orphan is nobody's": the owner's Stop hook (a direct child born with Corc's Stop helper) ran a nested `claude`, whose own hook outlived that tree and left the
  /// CLI's: launchd took it. It came under a hook, so it is the CLI's own: retire spares it (lane-mark12 item 2), and no look lists it. One whose origin no record kept is spared
  /// too: the leak side. One that came under the agent's job, born mid-turn, keeps the work rules: never spared.
  func testAnOrphanKeepsTheClassOfTheTreeItCameFrom() throws {
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40)])
    let fromHook = TrackedProcessTree.Orphan(process: identity(795, at: 45), origin: identity(792, at: 39.99))
    let fromWork = TrackedProcessTree.Orphan(process: identity(796, at: 31), origin: identity(793, at: 30))
    let unknown = TrackedProcessTree.Orphan(process: identity(797, at: 50), origin: nil)
    let names: [Int32: String] = [795: "Python", 796: "node", 797: "osascript"]

    let spared = ProtectedOperationScan.sparedOrphans([fromHook, fromWork, unknown], root: root(), turns: turns)
    let work = ProtectedOperationScan.workOrphans([fromHook, fromWork, unknown], root: root(), turns: turns, name: { names[$0] })

    XCTAssertEqual(spared.map(\.pid), [795, 797])
    XCTAssertEqual(spared.first?.startMicroseconds, micro(45))
    XCTAssertEqual(work.compactMap(\.pid), [796])
  }

  /// ⟲ lane-mark16 item 6 (review-mark6 MG), mutant "a helper orphan is spared": an orphan of the CLI's own that runs one of git's background helpers (the fsmonitor or
  /// credential-cache daemon) is never spared: it ends with the old CLI (Chase's ruling of 2026-11-06). The same orphans running anything else are spared, as above.
  func testAnOrphanThatRunsGitsHelperIsNeverSpared() throws {
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40)])
    let fromHook = TrackedProcessTree.Orphan(process: identity(795, at: 45), origin: identity(792, at: 39.99))
    let unknown = TrackedProcessTree.Orphan(process: identity(797, at: 50), origin: nil)

    let plain = ProtectedOperationScan.sparedOrphans([fromHook, unknown], root: root(), turns: turns, isGitHelper: { _ in false })
    let helpers = ProtectedOperationScan.sparedOrphans([fromHook, unknown], root: root(), turns: turns, isGitHelper: { $0 == 795 || $0 == 797 })

    XCTAssertEqual(plain.map(\.pid), [795, 797], "control: the CLI's own orphans are spared")
    XCTAssertEqual(helpers, [], "MG: an orphan that runs git's helper was spared, so it outlives the old CLI")
  }

  /// ⟲ Mutant "an orphan of the agent's work is nobody's": the agent's dev server, daemonized under its Bash call's shell (born 30, in the turn), outlived that shell and left the CLI's
  /// tree. It keeps the work rules: the looks list it (`workOrphans`), so it holds below the mark and is named, and a run at the mark stops it only from its begin list. Never spared.
  /// What a launch-time server started is work too; what a startup child or Corc's helper started is in no list, as in the tree, and ends with it.
  func testAnOrphanOfTheAgentsWorkKeepsTheWorkRules() throws {
    let turns = try claudeTurns([start, (prompt(), 20), (tool("PreToolUse", "Bash", "toolu_W"), 29.9), (tool("PostToolUse", "Bash", "toolu_W"), 30.2), (stop(), 40)])
    let server = entry(803, at: 16.5, "node")
    let launchTime = LaunchTimeProcesses().noting([root(), server], root: 700, hasTurnActivity: false)
    let fromWork = TrackedProcessTree.Orphan(process: identity(800, at: 31), origin: identity(799, at: 30))
    let fromLaunch = TrackedProcessTree.Orphan(process: identity(804, at: 50), origin: identity(803, at: 16.5))
    let fromStartup = TrackedProcessTree.Orphan(process: identity(806, at: 52), origin: identity(805, at: 2))
    let names: [Int32: String] = [800: "node", 804: "chrome", 806: "python3"]
    let orphans = [fromWork, fromLaunch, fromStartup]

    let work = ProtectedOperationScan.workOrphans(orphans, root: root(), turns: turns, launchTime: launchTime, name: { names[$0] })
    let spared = ProtectedOperationScan.sparedOrphans(orphans, root: root(), turns: turns, launchTime: launchTime)

    XCTAssertEqual(work.compactMap(\.pid), [800, 804])
    XCTAssertEqual(work.map(\.cliOwn), [nil, nil])
    XCTAssertEqual(work.first?.parent, 1, "launchd took it")
    XCTAssertEqual(work.first.map(\.isStoppedAtTheMark), true, "a mark run may stop it from its begin list")
    XCTAssertEqual(spared, [])
  }

  /// ⟲ lane-mark12 item 2, mutant "a Stop hook's orphan is waited for": the owner's Stop hook (born with Corc's Stop helper at 40) ran a nested `claude`, whose own hook outlived
  /// that tree. Claude's Stop phase ends when its own direct hooks end, so nothing waits for it: no list names it, and retire spares it. So with one from the hook of a turn
  /// before, and one from what the CLI started between turns.
  func testAnOrphanOfAStopHookIsSparedAndInNoList() throws {
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 20), (prompt("p2"), 30), (stop("p2"), 40)])
    let fromStopHook = TrackedProcessTree.Orphan(process: identity(810, at: 45), origin: identity(809, at: 39.99))
    let fromEarlierHook = TrackedProcessTree.Orphan(process: identity(812, at: 46), origin: identity(811, at: 19.99))
    let fromBetweenTurns = TrackedProcessTree.Orphan(process: identity(814, at: 47), origin: identity(813, at: 25))
    let names: [Int32: String] = [810: "Python", 812: "node", 814: "node"]
    let orphans = [fromStopHook, fromEarlierHook, fromBetweenTurns]

    XCTAssertEqual(ProtectedOperationScan.sparedOrphans(orphans, root: root(), turns: turns).map(\.pid), [810, 812, 814])
    XCTAssertEqual(ProtectedOperationScan.workOrphans(orphans, root: root(), turns: turns, name: { names[$0] }), [])
  }

  /// ⟲ lane-mark12 item 13 (lane-mark11 F3, a kill at the mark), mutant "an orphan's origin has no name": Claude runs its hooks and its status line through `/bin/sh -c`, and a
  /// direct `sh` child born inside a turn is a hook shell, never the agent's work (`directChild`). Its orphan keeps that class by the name its origin had when the tracker recorded
  /// it: the CLI's own, so retire spares it and no look lists it. With no name it read as the agent's work: held, named, and stoppable from a begin list at the mark. An orphan
  /// whose origin's name couldn't be read still keeps the work rules there (a stall at worst, never a kill unasked).
  func testAnOrphanOfAHookShellKeepsItsClass() throws {
    let turns = try claudeTurns([start, (prompt(), 10), (stop(), 40)])
    let fromShell = TrackedProcessTree.Orphan(process: identity(830, at: 26), origin: identity(829, at: 25), originName: "sh")
    let unnamed = TrackedProcessTree.Orphan(process: identity(832, at: 27), origin: identity(831, at: 25.5))
    let names: [Int32: String] = [830: "node", 832: "node"]

    XCTAssertEqual(ProtectedOperationScan.sparedOrphans([fromShell, unnamed], root: root(), turns: turns).map(\.pid), [830])
    XCTAssertEqual(ProtectedOperationScan.workOrphans([fromShell, unnamed], root: root(), turns: turns, name: { names[$0] }).compactMap(\.pid), [832])
  }

  // MARK: lane-mark12 item 3: an orphan's class never ages (review-mark3 R5-3)

  /// `count` turns of real lines, 100 s apart, each 50 s long: a prompt at 100 + 100 n, its `Stop` at 150 + 100 n, each born.
  private func turns(_ count: Int) throws -> AgentTurnWindows {
    var lines = [start]
    for index in 0..<count {
      let at = Double(index) * 100
      lines.append((prompt("p\(index)"), 100 + at))
      lines.append((stop("p\(index)"), 150 + at))
    }
    return try claudeTurns(lines)
  }

  /// ⟲ lane-mark12 item 3 (review-mark3 R5-3, probe P1), mutant "a gone origin's verdict goes with it": the owner's Stop hook, born 10 ms after turn 1's end, started a daemon and
  /// ended; launchd took the daemon. The look 31 s after the hook's birth fixed its verdict (a hook), and the looks after keep it while the orphan names it. Turns on, turn 1's
  /// window is gone, yet the orphan is still the CLI's own: retire spares it (item 2), and no list names it. Re-placed by the windows, it read as the agent's work, and retire ended
  /// it unnamed. An origin no look saw alive gets its verdict at the first look 30 s past its birth, the same way. First the probe's own windows (60 turns, each end born, no other
  /// stamp), then real lines: 140 turns, so the turns' own `Stop` stamps (256 kept) are gone too.
  func testAHooksOrphanKeepsItsClassTurnsOn() throws {
    let hook = entry(7000, at: 150.01, "node")
    let orphan = TrackedProcessTree.Orphan(process: identity(7001, at: 151), origin: identity(7000, at: 150.01), originName: "node")
    let unseen = TrackedProcessTree.Orphan(process: identity(7003, at: 251), origin: identity(7002, at: 250.01), originName: "node")
    func probeTurns(_ count: Int) -> AgentTurnWindows {
      AgentTurnWindows(
        (0..<count).map { AgentTurnWindows.Window(start: at(100 + Double($0) * 100), end: at(150 + Double($0) * 100), isEndBorn: true) }, provider: .claude)
    }
    for (early, later) in [(probeTurns(3), probeTurns(60)), (try turns(3), try turns(140))] {
      let note = "\(later.windows.count) windows, \(later.stamps.count) stamps"
      XCTAssertGreaterThan(later.recordedSince ?? .distantPast, at(160), "turn 1's window was dropped: \(note)")
      let now = at(100 * Double(later.windows.count + 20))

      var verdicts = ChildVerdicts().noting([root(), hook], root: 700, turns: early, at: at(181.1))
      verdicts = verdicts.noting([root()], root: 700, turns: early, at: at(281.1), orphanOrigins: [orphan, unseen].compactMap(\.origin))
      verdicts = verdicts.noting([root()], root: 700, turns: later, at: now, orphanOrigins: [orphan, unseen].compactMap(\.origin))

      XCTAssertEqual(ProtectedOperationScan.sparedOrphans([orphan, unseen], root: root(), turns: later, verdicts: verdicts).map(\.pid), [7001, 7003], note)
      XCTAssertEqual(ProtectedOperationScan.workOrphans([orphan, unseen], root: root(), turns: later, verdicts: verdicts, name: { _ in "python3" }), [], note)
      let fresh = ChildVerdicts().noting([root()], root: 700, turns: later, at: now)
      XCTAssertEqual(
        ProtectedOperationScan.sparedOrphans([orphan], root: root(), turns: later, verdicts: fresh), [], "with no verdict kept, the probe's repro: \(note)")
    }
  }

  /// A sub-agent's tool-call line, with the call's id.
  private func subAgentTool(_ event: String, _ id: String) -> [String: Any] {
    ["hook_event_name": event, "tool_name": "Bash", "tool_input": ["command": "x"], "prompt_id": "p0", "agent_id": "sa1", "agent_type": "general-purpose", "tool_use_id": id]
  }

  /// ⟲ The same rule the other way (review-mark3 R5-3): a background sub-agent's job, born at 200.5 inside its Bash call 200..201 while the lead was idle, daemonized and its
  /// shell ended. 260 more of the sub-agent's calls later, that stretch has rolled off the windows (they keep 256), and the windows place 200.5 between the lead's turns: the CLI's
  /// own, spared, a leak. With its verdict kept it stays the agent's work: listed, held below the mark and named. And an origin that was Corc's own helper is that by its name,
  /// never placed by time: in no list, and it ends with the tree, as in it.
  func testASubAgentsWorkOrphanKeepsTheWorkRulesOnceItsCallRolledOff() throws {
    let job = TrackedProcessTree.Orphan(process: identity(7011, at: 205), origin: identity(7010, at: 200.5), originName: "zsh")
    let helper = TrackedProcessTree.Orphan(process: identity(7013, at: 151), origin: identity(7012, at: 150.01), originName: ProtectedOperationScan.helperName)
    let lead: [(stdin: [String: Any], seconds: Double)] = [start, (prompt("p0"), 100), (stop("p0"), 150), (subAgentTool("PreToolUse", "s0"), 200), (subAgentTool("PostToolUse", "s0"), 201)]
    let early = try claudeTurns(lead)
    let more = (1...260).flatMap { index in
      [(stdin: subAgentTool("PreToolUse", "s\(index)"), seconds: 1_000 + Double(index)), (stdin: subAgentTool("PostToolUse", "s\(index)"), seconds: 1_000.5 + Double(index))]
    }
    let later = try claudeTurns(lead + more)
    XCTAssertEqual(later.place(at(200.5), reach: AgentTurnWindows.claudeHookReach), .betweenTurns, "the call rolled off")

    var verdicts = ChildVerdicts().noting([root()], root: 700, turns: early, at: at(231), orphanOrigins: [job, helper].compactMap(\.origin))
    verdicts = verdicts.noting([root()], root: 700, turns: later, at: at(1_300), orphanOrigins: [job, helper].compactMap(\.origin))

    XCTAssertEqual(ProtectedOperationScan.workOrphans([job, helper], root: root(), turns: later, verdicts: verdicts, name: { _ in "node" }).compactMap(\.pid), [7011])
    XCTAssertEqual(ProtectedOperationScan.sparedOrphans([job, helper], root: root(), turns: later, verdicts: verdicts), [])
  }

  // MARK: lane-mark12 item 6: a still-open tool call's own work

  /// ⟲ lane-mark12 item 6 (review-mark3 R5-5), mutant "an open call's work is a background process": the agent's Bash call starts at 20 and its `npm test` is born at 20.5. While
  /// the call runs (no `PostToolUse` yet) it is the call's own foreground work: no background process, so no banner and no floating ask mid-turn. Once the call ends with it still
  /// running, it is one, as before.
  func testAStillOpenCallsOwnWorkIsNoBackgroundProcess() throws {
    let open = try claudeTurns([start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_T"), 20)])
    let ended = try claudeTurns([start, (prompt(), 10), (tool("PreToolUse", "Bash", "toolu_T"), 20), (tool("PostToolUse", "Bash", "toolu_T"), 25)])
    let npm = entry(840, at: 20.5, "npm")
    let node = entry(841, parent: 840, at: 20.6, "node")

    XCTAssertEqual(read([npm, node], open, now: 60).held, [])
    XCTAssertEqual(read([npm, node], ended, now: 60).held, [840, 841])
  }

  // MARK: Item 5: Codex's reach before a turn's end (review-mark3 F6)

  /// ⟲ Mutant "no reach before the end": a Codex turn 100..160, by its rollout's own records as the machine folds them (Codex writes no hook lines): `task_started`, a command's call
  /// record 150..159.6, `task_complete` at 160. `notify`, born 0.3 s before `task_complete`'s stamp (the rollout's clock against the kernel's), is a hook: waited for, never held.
  /// The command's job, born in its call 0.4 s before the end, stays work: the agent's own end comes after its calls. So does one born mid-turn outside every call.
  func testCodexNotifyBornJustBeforeTaskCompleteIsAHook() {
    var machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: at(100), kind: .turnStarted(turnID: "t1")))
    machine = machine.notingCodexToolCall(.started(callID: "call_1"), at: at(150)).notingCodexToolCall(.ended(callID: "call_1"), at: at(159.6))
    machine = machine.applying(AgentSignal(generation: 1, at: at(160), kind: .turnEnded(TurnEnd(turnID: "t1"))))
    let turns = machine.turnWindows
    XCTAssertEqual(turns.provider, .codex)

    let read = read([entry(770, at: 159.7, "notify-send"), entry(771, at: 159.6, "zsh"), entry(772, at: 140, "node")], turns, now: 200, root: root("codex"))

    XCTAssertEqual(read.held, [771, 772])
    XCTAssertEqual(read.waited, [770])
    XCTAssertEqual(read.kinds, [.hook])
  }
}
