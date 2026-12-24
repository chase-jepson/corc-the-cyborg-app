@testable import AgentSignalsCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-mark14 item 1 (review-mark5 F1, R5-E/F/H): a child's startup decision settles once, with its placement, at `ChildVerdicts.settleAfter`. The windows keep only the newest
/// 100 calls of a turn, 50 turns and 256 stamps, so a decision read again at each look changed as records rolled off: a Continue-turn job turned into a startup child (never held
/// or named, ended unnamed at retire), and the kickoff Stop hook's orphan lost its sparing. Hook lines go through the real path, as `HookLinePlacementTests` does.
final class StartupVerdictSettleTests: XCTestCase {
  private let base: Double = 1_000_000
  private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: base + seconds) }
  private func micro(_ seconds: Double) -> UInt64 { UInt64(((base + seconds) * 1_000_000).rounded()) }

  // MARK: Support

  private func entry(_ pid: Int32, parent: Int32 = 700, at seconds: Double, _ name: String) -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: pid, parent: parent, startMicroseconds: micro(seconds), name: name, processGroup: parent == 700 ? pid : parent)
  }

  private func root() -> ProcessSnapshotEntry {
    ProcessSnapshotEntry(pid: 700, parent: 1, startMicroseconds: micro(0), name: "claude.exe", processGroup: 700)
  }

  private func identity(_ pid: Int32, at seconds: Double) -> ProcessStartIdentity {
    ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: micro(seconds))
  }

  /// One Claude hook line as Corc's helper writes it (its helper born at `seconds`, written 50 ms later), read back by the App's reader.
  private func line(_ stdin: [String: Any], at seconds: Double) throws -> ClaudeHookEvent {
    var fields: [String: Any] = ["session_id": "s", "transcript_path": "/private/tmp/t.jsonl"]
    fields.merge(stdin) { $1 }
    let event = fields["hook_event_name"] as? String ?? ""
    let data = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: fields), event: event, agent: "agent-1", generation: 1, at: at(seconds + 0.05), born: at(seconds))
    let reader = SignalSpoolReader(agent: "agent-1", generation: 1, subscription: .claudePersonal)
    guard case .hook(let hook) = reader.read(line: data.dropLast(), now: at(seconds + 0.1)) else { throw XCTSkip("not a hook line") }
    return hook
  }

  /// The pane's windows after `lines`, folded as `AgentPaneSignals` folds a hook line.
  private func claudeTurns(_ lines: [(stdin: [String: Any], seconds: Double)]) throws -> AgentTurnWindows {
    try lines.reduce(AgentInputStateMachine(subscription: .claudePersonal, generation: 1)) { machine, next in
      let hook = try line(next.stdin, at: next.seconds)
      return machine.notingHookRun(hook).applying(hook.signal)
    }.turnWindows
  }

  private func prompt(_ id: String) -> [String: Any] { ["hook_event_name": "UserPromptSubmit", "prompt_id": id, "prompt": "fix it"] }
  private func stop(_ id: String) -> [String: Any] {
    ["hook_event_name": "Stop", "prompt_id": id, "last_assistant_message": "Done.", "background_tasks": [], "stop_hook_active": false]
  }
  private func tool(_ event: String, _ name: String, _ id: String, prompt: String) -> [String: Any] {
    ["hook_event_name": event, "tool_name": name, "tool_input": ["command": "x"], "prompt_id": prompt, "tool_use_id": id]
  }

  /// A fresh session (CLI born at 0): `SessionStart` 0.5, kickoff 1.5, its `Stop` 2.38, Continue 4.0, the agent restarts its dev server in a `Bash` call 6.0..6.1.
  private var freshContinue: [(stdin: [String: Any], seconds: Double)] {
    let kickoff: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"]
    return [
      (["hook_event_name": "SessionStart", "source": "startup"], 0.5), (kickoff, 1.5), (stop("kick"), 2.38), (prompt("p2"), 4.0),
      (tool("PreToolUse", "Bash", "toolu_D", prompt: "p2"), 6.0), (tool("PostToolUse", "Bash", "toolu_D", prompt: "p2"), 6.1),
    ]
  }

  /// `count` more turns, prompt and `Stop` 5 s apart, from 300 s on: they push every record of the first 15 s out of the windows (50 turns kept, 256 stamps).
  private func laterTurns(_ count: Int) -> [(stdin: [String: Any], seconds: Double)] {
    (0..<count).flatMap { index in [(prompt("q\(index)"), 300 + Double(index) * 10), (stop("q\(index)"), 305 + Double(index) * 10)] }
  }

  /// What the scan's lists read with `verdicts`: held (`backgroundProcesses`) and waited for (`helpersInFlight`).
  private func read(_ tree: [ProcessSnapshotEntry], _ turns: AgentTurnWindows, _ verdicts: ChildVerdicts) -> (held: [Int32], waited: [Int32]) {
    let held = ProtectedOperationScan.backgroundProcesses(in: tree, root: 700, turns: turns, verdicts: verdicts).compactMap(\.pid)
    let waited = ProtectedOperationScan.helpersInFlight(in: tree, root: 700, turns: turns, verdicts: verdicts).compactMap(\.pid)
    return (held, waited)
  }

  // MARK: R5-E, R5-F, R5-H

  /// ⟲ review-mark5 R5-E, mutant "a settled child is read for its startup again": the Continue turn's dev server (R4-1's own case), born inside its `Bash` call 6.05 s after its CLI,
  /// is the agent's work. The same turn then runs 120 more calls (a turn keeps its newest 100), so the dev server's call rolls off. It stays the agent's work: held and named.
  func testAContinueTurnJobStaysWorkOnceItsCallRollsOff() throws {
    let tree = [root(), entry(770, at: 6.05, "zsh"), entry(771, parent: 770, at: 6.06, "node")]
    let early = try claudeTurns(freshContinue + [(tool("PreToolUse", "Read", "r0", prompt: "p2"), 20), (tool("PostToolUse", "Read", "r0", prompt: "p2"), 20.5)])
    var verdicts = ChildVerdicts().noting(tree, root: 700, turns: early, at: at(40))
    XCTAssertEqual(read(tree, early, verdicts).held, [770, 771], "control: the agent's work while its call is kept")

    let calls = (0..<120).flatMap { index in
      [(tool("PreToolUse", "Read", "r\(index)", prompt: "p2"), 20 + Double(index)), (tool("PostToolUse", "Read", "r\(index)", prompt: "p2"), 20.5 + Double(index))]
    }
    let later = try claudeTurns(freshContinue + calls + [(stop("p2"), 200)])
    XCTAssertFalse(later.isInsideAToolCall(at(6.05), reach: AgentTurnWindows.claudeHookReach), "control: the job's call rolled off")
    verdicts = verdicts.noting(tree, root: 700, turns: later, at: at(210))

    XCTAssertEqual(read(tree, later, verdicts).held, [770, 771], "R5-E: the job turned into a startup child once its call rolled off")
  }

  /// ⟲ review-mark5 R5-F, the same mutant: the Continue turn itself rolls off, 55 turns on. The job stays the agent's work.
  func testAContinueTurnJobStaysWorkOnceItsTurnRollsOff() throws {
    let tree = [root(), entry(772, at: 6.05, "zsh")]
    let lines = freshContinue + [(stop("p2"), 9.0)]
    let early = try claudeTurns(lines)
    var verdicts = ChildVerdicts().noting(tree, root: 700, turns: early, at: at(40))
    XCTAssertEqual(read(tree, early, verdicts).held, [772], "control: the agent's work while its turn is kept")

    let later = try claudeTurns(lines + laterTurns(55))
    XCTAssertGreaterThan(later.recordedSince ?? .distantPast, at(9.0), "control: the Continue turn rolled off")
    verdicts = verdicts.noting(tree, root: 700, turns: later, at: at(900))

    XCTAssertEqual(read(tree, later, verdicts).held, [772], "R5-F: the job turned into a startup child once its turn rolled off")
  }

  /// ⟲ review-mark5 R5-H, the same mutant: the owner's kickoff Stop hook (born 10 ms before Corc's Stop helper: a hook, R4-2) leaves an orphan, which retire spares as the CLI's
  /// own. 140 turns on, the kickoff's `Stop` stamp rolled off (256 kept, two a turn). The orphan is still the CLI's own: spared, never ended at retire.
  func testAKickoffStopHooksOrphanStaysSparedOnceTheKickoffRollsOff() throws {
    let lines = Array(freshContinue.prefix(3))
    let early = try claudeTurns(lines)
    let hook = entry(780, at: 2.37, "Python")
    var verdicts = ChildVerdicts().noting([root(), hook], root: 700, turns: early, at: at(40))
    let orphan = TrackedProcessTree.Orphan(process: identity(781, at: 3.0), origin: identity(780, at: 2.37), originName: "Python")
    XCTAssertEqual(ProtectedOperationScan.sparedOrphans([orphan], root: root(), turns: early, verdicts: verdicts).map(\.pid), [781], "control: spared at first")

    let later = try claudeTurns(lines + laterTurns(140))
    XCTAssertFalse(later.isNearAnAgentsEnd(at(2.37), reach: AgentTurnWindows.claudeHookReach), "control: the kickoff's Stop stamp rolled off")
    verdicts = verdicts.noting([root()], root: 700, turns: later, at: at(2_000), orphanOrigins: [identity(780, at: 2.37)])

    XCTAssertEqual(
      ProtectedOperationScan.sparedOrphans([orphan], root: root(), turns: later, verdicts: verdicts).map(\.pid), [781],
      "R5-H: the kickoff Stop hook's orphan lost its sparing once the kickoff rolled off")
    XCTAssertEqual(ProtectedOperationScan.workOrphans([orphan], root: root(), turns: later, verdicts: verdicts, name: { _ in "node" }), [])
  }

  /// Before its verdict settles, the windows decide at each look, as before: the Continue-turn job is the agent's work at 10 s, and the MCP launcher a startup child.
  func testBeforeTheSettleTheWindowsDecideNow() throws {
    let turns = try claudeTurns(freshContinue)
    let job = entry(773, at: 6.05, "zsh")
    let launcher = entry(774, at: 1.5 - 0.159, "node")
    let tree = [root(), job, launcher]
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(10))
    XCTAssertEqual(verdicts.count, 0, "settled before 30 s")
    XCTAssertEqual(read(tree, turns, verdicts).held, [773])
    XCTAssertEqual(read(tree, turns, verdicts).waited, [])
  }

  // MARK: lane-mark13 8a's pins, after the settle and after roll-off

  /// ⟲ Mutant "the settle places a startup child by the windows": 8a's MCP launcher, born 0.159 s before its kickoff prompt's helper and 0.1 s after it, is a startup child at
  /// 40 s and still one 55 turns on: no list holds or waits for it. Placed by the windows instead, it would be the kickoff prompt's hook and hold every rotated session.
  func testTheMCPLauncherStaysAStartupChildAfterTheSettleAndRollOff() throws {
    let kickoff: [String: Any] = ["hook_event_name": "UserPromptSubmit", "prompt_id": "kick", "prompt": "Corc handoff: you are a fresh session"]
    let lines: [(stdin: [String: Any], seconds: Double)] = [(["hook_event_name": "SessionStart", "source": "startup"], 0.3), (kickoff, 0.56), (stop("kick"), 3.06)]
    let tree = [root(), entry(830, at: 0.56 - 0.159, "node"), entry(831, parent: 830, at: 0.9, "node"), entry(832, at: 0.66, "node")]
    let early = try claudeTurns(lines)
    var verdicts = ChildVerdicts().noting(tree, root: 700, turns: early, at: at(40))
    XCTAssertEqual(verdicts.count, 2)
    XCTAssertEqual(read(tree, early, verdicts).held, [], "after the settle")
    XCTAssertEqual(read(tree, early, verdicts).waited, [], "after the settle")

    let later = try claudeTurns(lines + laterTurns(55))
    verdicts = verdicts.noting(tree, root: 700, turns: later, at: at(900))
    XCTAssertEqual(read(tree, later, verdicts).held, [], "after roll-off")
    XCTAssertEqual(read(tree, later, verdicts).waited, [], "after roll-off")
  }

  /// 8a's kickoff Stop hook (R4-2), born 10 ms before Corc's Stop helper, is a hook at 40 s and still one 55 turns on: waited for, never the agent's work.
  func testTheKickoffStopHookStaysAHookAfterTheSettleAndRollOff() throws {
    let lines = Array(freshContinue.prefix(3))
    let tree = [root(), entry(834, at: 2.37, "Python")]
    let early = try claudeTurns(lines)
    var verdicts = ChildVerdicts().noting(tree, root: 700, turns: early, at: at(40))
    XCTAssertEqual(read(tree, early, verdicts).waited, [834])
    let later = try claudeTurns(lines + laterTurns(55))
    verdicts = verdicts.noting(tree, root: 700, turns: later, at: at(900))
    XCTAssertEqual(read(tree, later, verdicts).waited, [834], "after roll-off")
    XCTAssertEqual(read(tree, later, verdicts).held, [])
  }

  /// 8a's Q3: the agent's background shell born 0.005, 0.08 or 0.2 s after its `Bash` call's `PostToolUse`, 9 s after the CLI, is the agent's work at 40 s and still 55 turns on.
  func testQ3sBackgroundShellStaysWorkAfterTheSettleAndRollOff() throws {
    let lines: [(stdin: [String: Any], seconds: Double)] = [
      (["hook_event_name": "SessionStart", "source": "startup"], 0.3), (prompt("p1"), 2.0), (tool("PreToolUse", "Bash", "toolu_Q3", prompt: "p1"), 8.9),
      (tool("PostToolUse", "Bash", "toolu_Q3", prompt: "p1"), 9.0), (stop("p1"), 12.0),
    ]
    let early = try claudeTurns(lines)
    let later = try claudeTurns(lines + laterTurns(55))
    for after in [0.005, 0.08, 0.2] {
      let tree = [root(), entry(840, at: 9.0 + after, "zsh"), entry(841, parent: 840, at: 9.0 + after + 0.01, "sleep")]
      var verdicts = ChildVerdicts().noting(tree, root: 700, turns: early, at: at(40))
      XCTAssertEqual(read(tree, early, verdicts).held, [840, 841], "after the settle, \(after) s after its call's end")
      verdicts = verdicts.noting(tree, root: 700, turns: later, at: at(900))
      XCTAssertEqual(read(tree, later, verdicts).held, [840, 841], "after roll-off, \(after) s after its call's end")
    }
  }

  /// 8a's Codex server, born 0.3 s before its first turn's `task_started`, is a startup child at 40 s and still one 55 turns on.
  func testTheCodexServerStaysAStartupChildAfterTheSettleAndRollOff() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let first = t0.addingTimeInterval(0.74)
    func micros(_ date: Date) -> UInt64 { UInt64((date.timeIntervalSince1970 * 1_000_000).rounded()) }
    let root = ProcessSnapshotEntry(pid: 100, parent: 1, startMicroseconds: micros(t0), name: "codex")
    let tree = [root, ProcessSnapshotEntry(pid: 101, parent: 100, startMicroseconds: micros(first.addingTimeInterval(-0.3)), name: "node")]
    let firstTurn = AgentTurnWindows.Window(start: first, end: first.addingTimeInterval(5))
    let early = AgentTurnWindows([firstTurn], provider: .codex)
    var verdicts = ChildVerdicts().noting(tree, root: 100, turns: early, at: t0.addingTimeInterval(40))
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: tree, root: 100, turns: early, verdicts: verdicts).map(\.pid), [])
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: tree, root: 100, turns: early, verdicts: verdicts).map(\.pid), [])

    let more = (0..<55).map { index in
      AgentTurnWindows.Window(start: t0.addingTimeInterval(300 + Double(index) * 10), end: t0.addingTimeInterval(305 + Double(index) * 10))
    }
    let later = AgentTurnWindows([firstTurn] + more, provider: .codex)
    verdicts = verdicts.noting(tree, root: 100, turns: later, at: t0.addingTimeInterval(900))
    XCTAssertEqual(ProtectedOperationScan.helpersInFlight(in: tree, root: 100, turns: later, verdicts: verdicts).map(\.pid), [], "after roll-off")
    XCTAssertEqual(ProtectedOperationScan.backgroundProcesses(in: tree, root: 100, turns: later, verdicts: verdicts).map(\.pid), [], "after roll-off")
  }

  // MARK: R5-G, a documented control (lane-mark14 List F5)

  /// review-mark5 R5-G, kept as a documented control, not a fix (the brief's List F5: do not widen the startup rule): a job the agent starts in a fresh session's first 15 s whose
  /// `PreToolUse` line was lost is in its turn but in no call and at no end, so it is a startup child: unseen, ended unnamed at retire. Main does the same. Widening the rule
  /// ("inside a turn is work") would make a launcher born late under load work again, and every rotated session would stall. Settled, it stays what it was.
  func testAJobWithALostPreLineInTheFirstFifteenSecondsIsAStartupChild() throws {
    let lines = Array(freshContinue.prefix(4)) + [(tool("PostToolUse", "Bash", "toolu_X", prompt: "p2"), 6.1), (stop("p2"), 9.0)]
    let turns = try claudeTurns(lines)
    let tree = [root(), entry(775, at: 5.9, "zsh")]
    let verdicts = ChildVerdicts().noting(tree, root: 700, turns: turns, at: at(40))
    XCTAssertEqual(turns.place(at(5.9), reach: AgentTurnWindows.claudeHookReach), .turn, "the windows place it in its turn")
    XCTAssertEqual(read(tree, turns, verdicts).held, [], "F5: a known class, as on main")
    XCTAssertEqual(read(tree, turns, verdicts).waited, [])
  }
}
