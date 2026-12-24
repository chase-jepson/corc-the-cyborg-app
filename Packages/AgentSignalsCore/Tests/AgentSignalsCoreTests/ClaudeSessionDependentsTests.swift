import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-install S1 — what a rotation would end with a Claude session's process: its in-process teammates, its
/// background sub-agents and its scheduled tasks. The session says so itself, in its own `Stop`:
/// `background_tasks` (entries `{id, type, status, description}`, an idle teammate still listed) and
/// `session_crons` — live on 2.1.296 in `docs/evidence/v1n-claude-subagent-shapes/hook-stdin-2.1.296.jsonl`,
/// copied verbatim to `Fixtures/claude/v1n-hook-stdin-2.1.296.jsonl`. A sub-agent's own hook line since that
/// `Stop` counts too. Unknown shapes hold (fail closed).
final class ClaudeSessionDependentsTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)

  private func stop(_ fields: [String: Any], at seconds: TimeInterval = 5) throws -> ClaudeHookEvent {
    var stdin = fields
    stdin["hook_event_name"] = "Stop"
    stdin["session_id"] = "s1"
    stdin["prompt_id"] = stdin["prompt_id"] ?? "p1"
    stdin["last_assistant_message"] = stdin["last_assistant_message"] ?? "ok"
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: "Stop", agent: testAgent, generation: 1,
      at: Clock.at(seconds))
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(seconds)) else {
      XCTFail("not a hook line: \(String(decoding: line, as: UTF8.self))")
      throw Fixture.FixtureError.missing("Stop")
    }
    return hook
  }

  private func dependents(_ fields: [String: Any]) throws -> SessionDependents {
    guard case .stop(let end) = try stop(fields).kind else {
      XCTFail("not a Stop")
      return .none
    }
    return end.dependents
  }

  private func task(_ type: Any?) -> [String: Any] {
    var entry: [String: Any] = ["id": "t00000001", "status": "running", "description": "x"]
    entry["type"] = type
    return entry
  }

  /// The V1n rows of `event`, as Claude wrote their stdin.
  private func liveRow(_ number: Int) throws -> (event: String, stdin: Data) {
    let rows = try Fixture.lines("claude/v1n-hook-stdin-2.1.296.jsonl")
    let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: rows[number - 1]) as? [String: Any])
    return (try XCTUnwrap(row["event"] as? String), try JSONSerialization.data(withJSONObject: try XCTUnwrap(row["stdin"])))
  }

  private func liveDependents(row number: Int) throws -> SessionDependents {
    let live = try liveRow(number)
    let line = ClaudeHookProjection.line(stdin: live.stdin, event: live.event, agent: testAgent, generation: 1, at: Clock.at(5))
    guard case .hook(let hook) = reader.read(line: line, now: Clock.at(5)), case .stop(let end) = hook.kind else {
      XCTFail("row \(number) is no Stop line")
      return .none
    }
    XCTAssertNil(hook.agentID, "the lead's own Stop never carries an agent id")
    return end.dependents
  }

  // MARK: The live shapes

  /// ⟲ V1n, live: a background sub-agent in flight (row 20), an in-process teammate — listed "running" while it
  /// sits idle (rows 44 and 77) — and a lead with nothing left (row 86).
  func testTheLiveStopsListTheirSubAgentAndTheirTeammate() throws {
    XCTAssertEqual(try liveDependents(row: 20), SessionDependents(subAgents: 1))
    XCTAssertEqual(try liveDependents(row: 44), SessionDependents(teammates: 1))
    XCTAssertEqual(try liveDependents(row: 77), SessionDependents(teammates: 1))
    XCTAssertEqual(try liveDependents(row: 86), .none)
  }

  /// ⟲ V1n, live: a sub-agent's tool hook carries the LEAD's session id, transcript path and prompt id, with
  /// `agent_id` and `agent_type` (row 19, 0.19 s before the lead's own `Stop` of that prompt id, row 20).
  func testTheLiveSubAgentToolLineCarriesTheLeadsPromptID() throws {
    let tool = try liveRow(19)
    let stop = try liveRow(20)
    let read = { (live: (event: String, stdin: Data)) -> ClaudeHookEvent? in
      let line = ClaudeHookProjection.line(stdin: live.stdin, event: live.event, agent: testAgent, generation: 1, at: Clock.at(5))
      guard case .hook(let hook) = self.reader.read(line: line, now: Clock.at(5)) else { return nil }
      return hook
    }
    let toolHook = try XCTUnwrap(read(tool))
    let stopHook = try XCTUnwrap(read(stop))
    XCTAssertEqual(toolHook.agentID, "a0000000000000002")
    XCTAssertEqual(toolHook.promptID, stopHook.promptID)
    XCTAssertEqual(toolHook.sessionID, stopHook.sessionID)
    XCTAssertEqual(toolHook.transcriptPath, stopHook.transcriptPath)
    XCTAssertEqual(
      toolHook.signal.kind,
      .subAgent(SubAgentSignal(agentID: "a0000000000000002", event: .toolStarted(name: "Bash"), agentType: toolHook.agentType)))
    XCTAssertNotNil(toolHook.agentType, "an agent's line names its kind")
  }

  // MARK: Reading the lists

  /// ⟲ Each task counts by its `type` word. Every listed task that is no teammate and no sub-agent is a
  /// background task the session owns — a monitor, a workflow, a cloud session (corc's ruling: fail closed).
  /// Only a background shell counts for nothing here: it is an OS child the rotation's process scan holds for.
  func testTasksCountByTheirTypeWord() throws {
    let listed = try dependents([
      "background_tasks": [task("teammate"), task("teammate"), task("subagent"), task("shell"), task("monitor"), task("workflow")],
      "session_crons": [["id": "c1", "schedule": "*/5 * * * *", "recurring": true, "prompt": "check"]],
    ])
    XCTAssertEqual(listed, SessionDependents(teammates: 2, subAgents: 1, backgroundTasks: 2, scheduledTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": [task("monitor")]]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": [task("cloud session")]]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": [task("shell"), task("shell")], "session_crons": []]), .none)
    XCTAssertEqual(try dependents([:]), .none, "a Stop with neither list")
  }

  /// ⟲ Unknown = hold: an entry with no `type`, a type word CommandOS does not know, an entry that is no
  /// object, a list that is no array, and crons that are no array each count as a background task (or one
  /// scheduled task).
  func testAShapeCommandOSDoesNotKnowHolds() throws {
    XCTAssertEqual(try dependents(["background_tasks": [task(nil)]]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": [task("swarm")]]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": [task(7), "t1", 3]]), SessionDependents(backgroundTasks: 3))
    XCTAssertEqual(try dependents(["background_tasks": 2]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": ["count": 2]]), SessionDependents(backgroundTasks: 1))
    XCTAssertEqual(try dependents(["session_crons": "one"]), SessionDependents(scheduledTasks: 1))
    XCTAssertEqual(try dependents(["background_tasks": NSNull(), "session_crons": NSNull()]), .none)
  }

  /// ⟲ A `Stop` line an older helper wrote counts its tasks and names no kind: they may be agents, so they
  /// hold. So does a count that is no whole number.
  func testAnOldSpoolLinesTasksHold() throws {
    let at = Clock.at(5).timeIntervalSince1970
    let old = #"{"agent":"\#(testAgent)","at":\#(at),"background_tasks":2,"event":"Stop","gen":1,"prompt_id":"p1","reply_head":"ok","reply_length":2,"session_id":"s1","src":"hook","v":1}"#
    guard case .hook(let hook) = reader.read(line: Data(old.utf8), now: Clock.at(5)), case .stop(let end) = hook.kind else {
      return XCTFail("not a Stop line")
    }
    XCTAssertEqual(end.dependents, SessionDependents(backgroundTasks: 2))
    XCTAssertEqual(end.backgroundTaskCount, 2)

    let forged = #"{"agent":"\#(testAgent)","at":\#(at),"background_teammates":"two","event":"Stop","gen":1,"session_crons":1.5,"session_id":"s1","src":"hook","v":1}"#
    guard case .hook(let odd) = reader.read(line: Data(forged.utf8), now: Clock.at(5)), case .stop(let oddEnd) = odd.kind else {
      return XCTFail("not a Stop line")
    }
    XCTAssertEqual(oddEnd.dependents, SessionDependents(backgroundTasks: 2))
  }

  /// ⟲ The counts stay through every trim of a line that is too long: a bare `Stop` line still says the session
  /// has a teammate.
  func testTheCountsSurviveEveryTrim() throws {
    let wide = String(repeating: "\u{1}", count: 300)
    let hook = try stop([
      "background_tasks": [task("teammate"), task("subagent")], "session_crons": [["id": "c1"]],
      "prompt_id": wide, "session_id": wide, "tool_name": wide, "error": wide, "reason": wide, "trigger": wide, "source": wide,
      "notification_type": wide,
    ])
    guard case .stop(let end) = hook.kind else { return XCTFail("not a Stop") }
    XCTAssertNil(end.replyHead, "the line was cut to its bare form")
    XCTAssertEqual(end.dependents, SessionDependents(teammates: 1, subAgents: 1, scheduledTasks: 1))
  }

  // MARK: The pane's fact

  private func machine(_ signals: [AgentSignal]) -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1)] + signals)
  }

  private func ended(_ dependents: SessionDependents, at seconds: TimeInterval, prompt: String = "p1") -> AgentSignal {
    signal(.turnEnded(TurnEnd(promptID: prompt, replyHead: "ok", replyLength: 2, dependents: dependents)), at: seconds)
  }

  private func tool(_ agent: String, at seconds: TimeInterval) -> AgentSignal {
    signal(.subAgent(SubAgentSignal(agentID: agent, event: .toolStarted(name: "Read"))), at: seconds)
  }

  /// ⟲ The newest clean turn end's list is the fact, and the refresh: a later `Stop` with an empty list clears
  /// it. A `Stop` read late, stamped before the newest, changes nothing.
  func testTheNewestStopsListIsTheFactAndAnEmptyOneClearsIt() {
    let listed = machine([ended(SessionDependents(teammates: 2, scheduledTasks: 1), at: 5)])
    XCTAssertEqual(listed.dependents, SessionDependents(teammates: 2, scheduledTasks: 1))

    let late = listed.applying(ended(SessionDependents(subAgents: 4), at: 3))
    XCTAssertEqual(late.dependents, SessionDependents(teammates: 2, scheduledTasks: 1))

    let cleared = listed.applying([signal(.promptSubmitted(promptID: "p2", markers: []), at: 8), ended(.none, at: 9, prompt: "p2")])
    XCTAssertEqual(cleared.dependents, .none)
  }

  /// ⟲ A sub-agent's own hook line since the last `Stop` counts when that `Stop` listed fewer agents: "alive at
  /// the last Stop, or seen since". Lines from before that `Stop` count for nothing, and an agent the list
  /// already covers is not counted twice.
  func testAgentsSeenSinceTheLastStopCount() {
    let before = machine([tool("fake-a", at: 2), tool("fake-b", at: 3), ended(.none, at: 5)])
    XCTAssertEqual(before.dependents, .none, "seen before a Stop that listed none: they ended")

    let since = before.applying([tool("fake-a", at: 6), tool("fake-b", at: 7), tool("fake-a", at: 8)])
    XCTAssertEqual(since.dependents, SessionDependents(subAgents: 2))

    // The listed teammate was seen before that Stop: its lines since are covered by the list.
    let covered = machine([tool("fake-mate", at: 3), ended(SessionDependents(teammates: 1), at: 5), tool("fake-mate", at: 6)])
    XCTAssertEqual(covered.dependents, SessionDependents(teammates: 1))
    // review-hold LOW 2: an agent FIRST seen after that Stop is in none of its lists. It counts on top, also
    // while the listed one sits silent — it must not hide behind it.
    let oneMore = covered.applying(tool("fake-nested", at: 7))
    XCTAssertEqual(oneMore.dependents, SessionDependents(teammates: 1, subAgents: 1))
    let behindASilentOne = machine([tool("fake-mate", at: 3), ended(SessionDependents(teammates: 1), at: 5), tool("fake-new", at: 7)])
    XCTAssertEqual(behindASilentOne.dependents, SessionDependents(teammates: 1, subAgents: 1))

    let firstTurn = AgentInputStateMachine(subscription: testAccount, generation: 1)
      .applying([signal(.sessionStarted(.startup), at: 0), signal(promptIn, at: 1), tool("fake-a", at: 2)])
    XCTAssertEqual(firstTurn.dependents, SessionDependents(subAgents: 1), "before the first Stop")
  }

  /// ⟲ A failed turn lists nothing, so the last list stands (stale means held). An exited CLI and a Codex pane
  /// have none.
  func testAFailedTurnKeepsTheListAndAnExitEndsIt() {
    let listed = machine([ended(SessionDependents(teammates: 1), at: 5)])
    let full = TurnFailure(error: "invalid_request", kind: .contextExhausted(ContextExhaustion(source: .failedTurn)))
    let failed = listed.applying([signal(.promptSubmitted(promptID: "p2", markers: []), at: 8), signal(.turnFailed(full), at: 9)])
    XCTAssertEqual(failed.dependents, SessionDependents(teammates: 1))

    XCTAssertEqual(failed.applying(signal(.sessionEnded(reason: "prompt_input_exit"), at: 10)).dependents, .none)

    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(signal(.turnEnded(TurnEnd(turnID: "t1", dependents: SessionDependents(teammates: 3))), at: 5))
    XCTAssertEqual(codex.dependents, .none)
  }

  /// ⟲ A reply longer than the machine keeps still carries its list.
  func testALongReplysListIsKept() {
    let long = String(repeating: "x", count: TurnEnd.heldReplyBytes * 2)
    let end = TurnEnd(promptID: "p1", replyHead: long, replyLength: long.utf8.count, dependents: SessionDependents(teammates: 1))
    XCTAssertEqual(machine([signal(.turnEnded(end), at: 5)]).dependents, SessionDependents(teammates: 1))
  }

  // MARK: The value

  func testWhatExceedsWhatWasPassed() {
    let two = SessionDependents(teammates: 2)
    XCTAssertTrue(two.exceeds(nil))
    XCTAssertFalse(SessionDependents.none.exceeds(nil))
    XCTAssertFalse(two.exceeds(two))
    XCTAssertFalse(SessionDependents(teammates: 1).exceeds(two), "one ended")
    XCTAssertTrue(SessionDependents(teammates: 3).exceeds(two))
    XCTAssertTrue(SessionDependents(teammates: 2, subAgents: 1).exceeds(two))
    XCTAssertTrue(SessionDependents(teammates: 2, backgroundTasks: 1).exceeds(two))
    XCTAssertTrue(SessionDependents(teammates: 2, scheduledTasks: 1).exceeds(two))
    XCTAssertTrue(SessionDependents(teammates: 1, subAgents: 1).exceeds(two), "another kind is another agent")
  }

  func testTheWords() {
    XCTAssertEqual(SessionDependents.none.listText, "")
    XCTAssertEqual(SessionDependents(teammates: 1).listText, "1 teammate")
    XCTAssertFalse(SessionDependents(teammates: 1).isPlural)
    XCTAssertEqual(SessionDependents(teammates: 2, subAgents: 1).listText, "2 teammates and 1 sub-agent")
    XCTAssertEqual(
      SessionDependents(teammates: 1, subAgents: 2, backgroundTasks: 1, scheduledTasks: 3).listText,
      "1 teammate, 2 sub-agents, 1 background task and 3 scheduled tasks")
    XCTAssertTrue(SessionDependents(teammates: 1, scheduledTasks: 1).isPlural)
    XCTAssertEqual(SessionDependents(teammates: -1).teammates, 0)
  }
}
