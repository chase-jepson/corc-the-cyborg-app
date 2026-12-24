import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// M3 (Chase, 2026-11-02: "Hold while a sub-agent runs"): once Codex typing is on, Corc holds its typed messages while a Codex sub-agent
/// runs, because a sub-agent's approval landing in the last moment before Enter could pick Allow. Every typed kind; when Corc can't tell,
/// it holds. Records are the captured ones: `codex/cx9-subagent-rollout.jsonl` (V2, V1) and `cx1-0164-rollout-turns.jsonl`.
final class CodexSubAgentLiveTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func cx9(_ run: String) throws -> [Data] {
    try Fixture.lines("codex/cx9-subagent-rollout.jsonl").compactMap { raw in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      guard object["cx9"] as? String == run else { return nil }
      return try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["line"]), options: [.sortedKeys])
    }
  }

  /// The ledger after each `subAgentThread` record of `lines`.
  private func fold(_ lines: [Data], from start: CodexSubAgentLedger = CodexSubAgentLedger()) -> [CodexSubAgentLedger] {
    var ledger = start
    return lines.compactMap { line in
      let parsed = CodexRolloutRecordParser.parse(line: line)
      guard parsed.record == .subAgentThread else { return nil }
      ledger = ledger.noting(parsed.subAgentLife, at: parsed.at)
      return ledger
    }
  }

  private static func record(_ item: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": ["type": "item_completed", "item": item]])
  }

  private static let thread = "00000000-0000-4000-8000-00000000c9a4"
  private static func stamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }
  private static var started: [String: Any] { ["type": "SubAgentActivity", "id": "call_1", "kind": "started", "agent_thread_id": thread] }
  private static var completed: [String: Any] { ["type": "SubAgentActivity", "id": "done", "kind": "completed", "agent_thread_id": thread] }

  // MARK: What the records say

  /// What the ledger says with no sub-agent's file read: every sub-agent named holds (`CodexSubAgentFilesTests` has the rest).
  private func unread(_ ledger: CodexSubAgentLedger) -> CodexSubAgentLiveness {
    ledger.liveness(launchedAt: Clock.at(0), files: [:], readAt: nil)
  }

  /// ⟲ V2's and V1's records alone say nothing of an end: Corc can't tell until the sub-agent's own file is read.
  func testTheCapturedRecordsAloneNeverEndASubAgent() throws {
    XCTAssertEqual(fold(try cx9("v2")).map(unread), [.cantTell, .cantTell, .cantTell])
    XCTAssertEqual(fold(try cx9("v1")).map(unread), [.cantTell, .cantTell])
  }

  /// ⟲ The real 0.164 replay: its sub-agent's own file ended, so nothing holds. With that file unread, it holds.
  func testTheCapturedReplayEndsWithNothingRunningOnceItsFileIsRead() throws {
    let ledger = try XCTUnwrap(fold(try Cx1Fixture.allRecords()).last)
    XCTAssertTrue(ledger.hasAny)
    XCTAssertEqual(unread(ledger), .cantTell)
    let ref = try XCTUnwrap(ledger.knownThreads.first)
    let end = try JSONSerialization.data(withJSONObject: ["type": "event_msg", "timestamp": "2026-11-02T06:58:46.000Z", "payload": ["type": "task_complete", "turn_id": "c", "last_agent_message": "x"]])
    let ended = CodexSubAgentTurns().noting(CodexRolloutRecordParser.parse(line: end))
    let file = [ref.id: CodexSubAgentFileRead.read(ended)]
    XCTAssertEqual(ledger.liveness(launchedAt: Clock.at(0), files: file, readAt: ref.firstAt?.addingTimeInterval(3600)), .none)
  }

  /// ⟲ Fail closed: an item with no thread, a kind no capture holds, a call with no id.
  func testWhatCorcCantReadHolds() throws {
    let file = [Self.thread: CodexSubAgentFileRead.read(CodexSubAgentTurns())]
    let cases: [[[String: Any]]] = [
      [["type": "SubAgentActivity", "id": "call_1", "kind": "started"]],
      [["type": "SubAgentActivity", "id": "x", "kind": "paused", "agent_thread_id": Self.thread]],
    ]
    for items in cases {
      let ledger = try XCTUnwrap(fold(try items.map(Self.record)).last)
      XCTAssertEqual(ledger.liveness(launchedAt: Clock.at(0), files: file, readAt: Clock.at(9)), .cantTell, "\(items)")
    }
    let noCall = try JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": ["type": "function_call", "name": "spawn_agent"]])
    XCTAssertEqual(fold([noCall]).last.map(unread), .cantTell)
  }

  /// ⟲ A resumed session's scan: what it names holds until its own file says, a file that can't be read holds, a file not there has none.
  /// Until the scan ends, the watch can't say.
  func testAResumedHistorySays() throws {
    let folder = try TempFolder()
    folders.append(folder)
    let body = String(decoding: try Self.record(Self.started), as: UTF8.self) + "\n"
    try folder.write("history.jsonl", body)
    XCTAssertEqual(unread(CodexThreadFiles.historySubAgents(CodexThreadFiles.openOnDisk(folder.path("history.jsonl")))), .cantTell)
    XCTAssertEqual(unread(CodexThreadFiles.historySubAgents(.failed)), .cantTell)
    XCTAssertEqual(unread(CodexThreadFiles.historySubAgents(.missing)), .none)
    let following = CodexThreadWatch().following("/private/tmp/rollout.jsonl")
    XCTAssertEqual(following.subAgentLiveness, .checking)
    XCTAssertEqual(following.withHistory(ofFollow: following.follow, subAgents: CodexSubAgentLedger()).subAgentLiveness, .none)
    XCTAssertEqual(following.withHistory(ofFollow: following.follow + 1, subAgents: CodexSubAgentLedger()).subAgentLiveness, .checking)
  }

  // MARK: The hold

  /// ⟲ Mutant "a live sub-agent not holding `.limitContinue`": every kind holds at every check, with words that name the sub-agent. Deliver
  /// Now and the limit's continue included: the risk is the same whoever asked. Over nothing else: no sub-agent, no hold.
  func testARunningSubAgentHoldsEveryKindAtEveryCheck() {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let quiet = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .mainConversation)
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeEnter] {
        let run = machine.seeingCodexSubAgents(.running)
        XCTAssertTrue(
          run.injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(9), context: quiet).holds.contains(.codexSubAgentRunning),
          "\(kind) \(checkpoint)")
        let unclear = machine.seeingCodexSubAgents(.cantTell)
        // Chase, 2026-11-03, "Hold, one click sends": only the owner's Deliver Now passes "can't tell". Every automatic kind holds.
        XCTAssertEqual(
          unclear.injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(9), context: quiet).holds.contains(.codexSubAgentUnclear),
          kind != .deliverNow, "\(kind) \(checkpoint)")
        let holds = machine.seeingCodexSubAgents(.none).injectionVerdict(for: kind, checkpoint: checkpoint, now: Clock.at(9), context: quiet).holds
        XCTAssertFalse(holds.contains(.codexSubAgentRunning), "\(kind)")
        XCTAssertFalse(holds.contains(.codexSubAgentUnclear), "\(kind)")
      }
    }
    XCTAssertEqual(InjectionHold.codexSubAgentRunning.text, "A Codex sub-agent is running, so Corc holds its messages until it ends.")
    XCTAssertEqual(
      InjectionHold.codexSubAgentUnclear.text,
      "Corc can't tell whether a Codex sub-agent in this session ended, so it holds its messages. Deliver Now sends one anyway.")
  }

  /// ⟲ Deliver Now passes "can't tell" and nothing else: every other hold stands, with the sub-agent's own gone. It never passes a running sub-agent or a scan still running.
  func testDeliverNowPassesOnlyCantTell() {
    let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .subAgent(label: nil))
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    let shown = machine.seeingCodexSubAgents(.cantTell).injectionVerdict(for: .deliverNow, now: Clock.at(9), context: context).holds
    XCTAssertFalse(shown.contains(.codexSubAgentUnclear))
    XCTAssertTrue(shown.contains(.codexSubAgentShown), "\(shown)")
    XCTAssertTrue(shown.contains(.firstTurnPending), "\(shown)")
    let withNothing = machine.seeingCodexSubAgents(.none).injectionVerdict(for: .deliverNow, now: Clock.at(9), context: context).holds
    XCTAssertEqual(shown, withNothing)
    for liveness in [CodexSubAgentLiveness.running, .checking] {
      let held = machine.seeingCodexSubAgents(liveness).injectionVerdict(for: .deliverNow, now: Clock.at(9), context: context).holds
      XCTAssertTrue(liveness.hold.map(held.contains) ?? false, "\(liveness)")
    }
  }

  /// ⟲ The whole path on the fake Codex: with a sub-agent Corc can't tell of, an automatic message writes no byte, and Deliver Now goes in.
  func testAnAutomaticSendHoldsAndDeliverNowGoesIn() async throws {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    try await pane.subAgentRecord("event_msg", ["type": "item_completed", "item": Self.started])
    await pane.advance(2)
    let held = await pane.runner().run(try messageWrite(), into: pane, writeAhead: LiveWriteAhead())
    XCTAssertEqual(held, .notWritten(InjectionHold.codexSubAgentUnclear.text))
    let sent = await pane.runner().run(try messageWrite(kind: .deliverNow), into: pane, writeAhead: LiveWriteAhead())
    guard case .recorded = sent else { return XCTFail("\(sent)") }
  }

  /// ⟲ N8's rule: a moment's "can't tell" asks nothing, one that has stood asks, and anything else ends it. No ask while a sub-agent runs.
  func testTheAskWaitsAndDoesNotFlap() {
    let wait = CodexSubAgentAskGate.askAfterSeconds
    var gate = CodexSubAgentAskGate().noting(.cantTell, at: Clock.at(0))
    XCTAssertFalse(gate.isDue(at: Clock.at(wait - 1)))
    gate = gate.noting(.cantTell, at: Clock.at(wait - 1))
    XCTAssertFalse(gate.isDue(at: Clock.at(wait - 1)))
    XCTAssertTrue(gate.isDue(at: Clock.at(wait)))
    XCTAssertFalse(gate.noting(.running, at: Clock.at(wait)).isDue(at: Clock.at(wait)))
    let flapping = gate.noting(.none, at: Clock.at(wait)).noting(.cantTell, at: Clock.at(wait + 1))
    XCTAssertFalse(flapping.isDue(at: Clock.at(wait + 2)))
    XCTAssertFalse(CodexSubAgentAskGate().noting(.running, at: Clock.at(0)).isDue(at: Clock.at(10 * wait)))
  }

  /// ⟲ A scan still running holds too, in its own true words: nothing yet says a sub-agent exists.
  func testAScanStillRunningHoldsInItsOwnWords() {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).seeingCodexSubAgents(.checking)
    let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), codexScreen: .mainConversation)
    for kind in WriteKind.allCases {
      XCTAssertTrue(machine.injectionVerdict(for: kind, now: Clock.at(9), context: context).holds.contains(.codexSubAgentChecking), "\(kind)")
    }
    XCTAssertEqual(InjectionHold.codexSubAgentChecking.text, "Corc is checking this session's log for a running Codex sub-agent.")
  }

  /// ⟲ Claude's behaviour does not change.
  func testAClaudePaneNeverHoldsForIt() {
    let machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1).seeingCodexSubAgents(.running)
    let context = VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker())
    for kind in WriteKind.allCases {
      XCTAssertFalse(machine.injectionVerdict(for: kind, now: Clock.at(9), context: context).holds.contains(.codexSubAgentRunning))
    }
  }

  /// ⟲ The whole path on the fake Codex: the spawn call and `started` read from the rollout hold every write with no byte; its own file's
  /// open turn says it runs; that file's end lets the next one through.
  func testThePaneHoldsWhileItsRolloutSaysARunAndWritesAfterItsEnd() async throws {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    try await pane.subAgentRecord("response_item", ["type": "function_call", "name": "spawn_agent", "call_id": "call_1"])
    try await pane.subAgentRecord("event_msg", ["type": "item_completed", "item": Self.started])
    await pane.advance(2)
    let open = CodexRolloutRecordParser.parse(line: try JSONSerialization.data(withJSONObject: ["type": "event_msg", "timestamp": Self.stamp(Clock.at(1)), "payload": ["type": "task_started", "turn_id": "c", "root_turn_id": "c"]]))
    let turns = CodexSubAgentTurns().noting(open)
    await pane.subAgentFiles([Self.thread: .read(turns)])
    let held = await pane.runner().run(try messageWrite(), into: pane, writeAhead: LiveWriteAhead())
    XCTAssertEqual(held, .notWritten(InjectionHold.codexSubAgentRunning.text))
    let none = await pane.writes
    XCTAssertEqual(none.filter { $0 != Data() }.count, none.count)
    let before = none.count
    try await pane.subAgentRecord("event_msg", ["type": "item_completed", "item": Self.completed])
    let close = CodexRolloutRecordParser.parse(line: try JSONSerialization.data(withJSONObject: ["type": "event_msg", "timestamp": Self.stamp(Clock.at(2)), "payload": ["type": "task_complete", "turn_id": "c", "last_agent_message": "x"]]))
    await pane.advance(CodexSubAgentLedger.endSettleSeconds + 2)
    await pane.subAgentFiles([Self.thread: .read(turns.noting(close))])
    let written = await pane.runner().run(try messageWrite(), into: pane, writeAhead: LiveWriteAhead())
    guard case .recorded = written else { return XCTFail("\(written)") }
    let after = await pane.writes
    XCTAssertGreaterThan(after.count, before)
  }

  /// ⟲ A sub-agent that starts past a write's first byte: no Enter, and the write ends `uncertain`.
  func testASubAgentStartingMidWriteStopsTheEnter() async throws {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    await pane.set { $0.startsSubAgentOnceWritten = true }
    let outcome = await pane.runner().run(try messageWrite(), into: pane, writeAhead: LiveWriteAhead())
    guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Data([0x0D])))
  }
}

private struct LiveWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
