import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// C0b3 delta 1 (codex-cli 0.161.0, `codex/c0b3-rollout-turns.jsonl`): a goal turn can start with its
/// root = itself — the first goal turn after a resume (GR) and the owner's `/goal` turn (G) — so
/// `root_turn_id` ≠ `turn_id` misses it. The goal's own item (`goal.internal_context`, or a daemon
/// recovery's) coming before any typed text in the turn tells the pane Codex began it on its own. The
/// turn's first user-role item is NOT the sign: `environment_context` opens every thread's first turn,
/// typed ones too (G row 9).
final class CodexRootGoalTurnTests: XCTestCase {
  private var folder: TempFolder!

  override func setUpWithError() throws {
    folder = try TempFolder()
    try folder.write("signals.jsonl", "")
  }

  override func tearDown() {
    folder.remove()
  }

  /// `lines` followed as the App follows a rollout, the pane launched at `launch`.
  private func followed(_ lines: [Data], launch: Date) throws -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    try folder.write("rollout.jsonl", lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: launch, launchVersion: "0.161.0", expectsStatusLine: false))
      .followingCLIFile(folder.path("rollout.jsonl"))
      .draining(now: launch.addingTimeInterval(60))
  }

  /// Every turn start the pane reported, in order: its id and whether Codex began it on its own.
  private func starts(_ events: [PaneSignalEvent]) -> [String] {
    events.compactMap { event in
      guard case .signal(let signal) = event, case .turnStarted(let id, let onItsOwn) = signal.kind else { return nil }
      return "\(id?.suffix(6) ?? "nil")\(onItsOwn ? " on its own" : "")"
    }
  }

  /// A user-role message of `turn` with `kinds`.
  private func userItem(_ text: String, kinds: [String], after base: Date, _ seconds: TimeInterval) throws -> Data {
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(base.addingTimeInterval(seconds))
    return try JSONSerialization.data(withJSONObject: [
      "timestamp": stamp, "type": "response_item",
      "payload": [
        "type": "message", "role": "user", "content": [["type": "input_text", "text": text]],
        "internal_chat_message_metadata_passthrough": ["content_item_kinds": kinds],
      ],
    ])
  }

  /// G's records with its goal item (the last user-role row) replaced by `replacement`.
  private func sessionG(replacingTheGoalItemWith replacement: [Data]) throws -> [Data] {
    var lines = try C0b3Fixture.records(session: "G")
    let goal = try XCTUnwrap(lines.lastIndex { String(decoding: $0, as: UTF8.self).contains("goal.internal_context") })
    lines.replaceSubrange(goal...goal, with: replacement)
    return lines
  }

  // MARK: Live

  /// ⟲ G1: the owner's `/goal` turn — root = turn, then developer messages, `environment_context`, and
  /// the goal's item — is told again as Codex's own at the goal item, once.
  func testTheOwnersGoalTurnIsCodexsOwn() throws {
    let (signals, events) = try followed(try C0b3Fixture.records(session: "G"), launch: C0b3Fixture.launch(of: "G"))
    XCTAssertEqual(starts(events), ["c0b301", "c0b301 on its own"])
    XCTAssertEqual(signals.machine.state, .working, "one turn, still running (killed with no end)")
  }

  /// ⟲ G2a: the resume's goal turn — root = turn, no input, 0.74 s after the launch — the same.
  func testAResumesGoalTurnIsCodexsOwn() throws {
    let lines = try C0b3Fixture.records(session: "G") + C0b3Fixture.records(session: "GR")
    let (signals, events) = try followed(lines, launch: C0b3Fixture.launch(of: "GR"))
    XCTAssertEqual(starts(events), ["c0b302", "c0b302 on its own"])
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
  }

  /// ⟲ AR: the handoff request and Continue, typed (pasted) — `user.text` first: never Codex's own.
  func testTypedTurnsAreNeverCodexsOwn() throws {
    let (_, events) = try followed(try C0b3Fixture.records(session: "AR"), launch: C0b3Fixture.launch(of: "AR"))
    XCTAssertEqual(starts(events), ["c0b304", "c0b305"])
  }

  // MARK: The rule

  /// ⟲ A thread's first turn typed: `environment_context` comes first there too, then the typed text — no
  /// "on its own" (keying on the first user-role item would say so).
  func testAFirstTurnOpenedByTheEnvironmentIsTheOwnersWhenTyped() throws {
    let base = C0b3Fixture.launch(of: "G")
    let typed = try userItem("fix the build", kinds: ["user.text"], after: base, 9.231)
    let (_, events) = try followed(try sessionG(replacingTheGoalItemWith: [typed]), launch: base)
    XCTAssertEqual(starts(events), ["c0b301"])
  }

  /// ⟲ Typed text before a goal item in the same turn: the owner began it.
  func testTypedTextFirstMakesTheTurnTheOwners() throws {
    let base = C0b3Fixture.launch(of: "G")
    let typed = try userItem("fix the build", kinds: ["user.text"], after: base, 9.225)
    let goal = try userItem(
      "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>",
      kinds: ["goal.internal_context"], after: base, 9.231)
    let (_, events) = try followed(try sessionG(replacingTheGoalItemWith: [typed, goal]), launch: base)
    XCTAssertEqual(starts(events), ["c0b301"])
  }

  /// ⟲ A daemon recovery's item (source, never run under `--no-daemon`) opens a turn on its own too.
  func testADaemonRecoveryItemOpensATurnOnItsOwn() throws {
    let base = C0b3Fixture.launch(of: "G")
    let recovery = try userItem(
      "<codex_internal_context source=\"daemon_recovery\">The server restarted and interrupted the previous turn.</codex_internal_context>",
      kinds: ["daemon_recovery.internal_context"], after: base, 9.231)
    let (_, events) = try followed(try sessionG(replacingTheGoalItemWith: [recovery]), launch: base)
    XCTAssertEqual(starts(events), ["c0b301", "c0b301 on its own"])
  }

  /// ⟲ A chained continuation (root ≠ turn, C0b2 G2) says so at its `task_started` — once, not again at
  /// its goal item, also when an `environment_context` (Codex writes one when the environment changed)
  /// comes before that item.
  func testAChainedContinuationIsToldOnce() throws {
    var lines = try C0b2Fixture.records(session: "G")
    let (_, live) = try followed(lines, launch: Clock.at(0))
    XCTAssertEqual(starts(live).filter { $0.hasSuffix("on its own") }.count, 1, "\(starts(live))")
    let goal = try XCTUnwrap(lines.lastIndex { C0b2Fixture.isMessage($0, role: "user") })
    let environment = try userItem(
      "<environment_context>\n  <cwd>/private/tmp/x</cwd>\n</environment_context>",
      kinds: ["environments.environment_context"], after: try XCTUnwrap(CodexRolloutRecordParser.parse(line: lines[goal]).at),
      -0.001)
    lines.insert(environment, at: goal)
    let (_, changed) = try followed(lines, launch: Clock.at(0))
    XCTAssertEqual(starts(changed).filter { $0.hasSuffix("on its own") }.count, 1, "\(starts(changed))")
  }

  /// ⟲ A turn that ended with no user item (the live `/compact` turn, C0b2 T5) waits for none after its
  /// end: a stray goal item outside any turn tells nothing, and opens no turn.
  func testAGoalItemAfterATurnEndTellsNothing() throws {
    let compaction = try C0b2Fixture.records(session: "A", turns: ["T5"])
    let end = try XCTUnwrap(CodexRolloutRecordParser.parse(line: try XCTUnwrap(compaction.last)).at)
    let stray = try userItem(
      "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n</codex_internal_context>",
      kinds: ["goal.internal_context"], after: end, 1)
    let (signals, events) = try followed(compaction + [stray], launch: Clock.at(0))
    XCTAssertFalse(starts(events).contains { $0.hasSuffix("on its own") }, "\(starts(events))")
    XCTAssertNotEqual(signals.machine.state, .working)
  }

  /// Which texts are Codex's own opening of a turn no one typed.
  func testTheTurnOpeningTexts() {
    XCTAssertTrue(CodexContextItem.opensTurnOnItsOwn(text: "<codex_internal_context source=\"goal\">\nContinue"))
    XCTAssertTrue(CodexContextItem.opensTurnOnItsOwn(text: "  <codex_internal_context source=\"daemon_recovery\">x"))
    XCTAssertFalse(CodexContextItem.opensTurnOnItsOwn(text: "<codex_internal_context source=\"user_goal\">\nUser set"))
    XCTAssertFalse(CodexContextItem.opensTurnOnItsOwn(text: "<codex_internal_context>\nx"))
    XCTAssertFalse(CodexContextItem.opensTurnOnItsOwn(text: "<environment_context>\n  <cwd>/private/tmp</cwd>"))
    XCTAssertFalse(CodexContextItem.opensTurnOnItsOwn(text: "continue toward the goal: source=\"goal\""))
    XCTAssertFalse(CodexContextItem.opensTurnOnItsOwn(text: "<codex_internal_context>\nsee source=\"goal\">"), "an attribute only")
  }
}
