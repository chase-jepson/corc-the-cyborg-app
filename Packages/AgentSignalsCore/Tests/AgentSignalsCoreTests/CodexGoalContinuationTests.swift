import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// C0b2 delta 2 (codex-cli 0.161.0, `codex/c0b2-rollout-turns.jsonl`): with a goal active, Codex starts a
/// continuation turn on its own, and its opening user message is Codex's template
/// (`<codex_internal_context source="goal">`, `content_item_kinds: ["goal.internal_context"]`). It is never
/// the owner's prompt: it moves no prompt time, takes no owner Enter, and confirms no write or rotation
/// nonce its objective repeats.
final class CodexGoalContinuationTests: XCTestCase {
  private var folders: [TempFolder] = []
  private let nonce = "0123456789abcdef"
  /// A record watch for `nonce`, as a write or a rotation keeps one.
  private let watch = UUID()

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func parsed(_ lines: [Data]) -> [CodexRolloutLine] {
    lines.map(CodexRolloutRecordParser.parse(line:))
  }

  private func userMessages(_ lines: [Data]) -> [(text: String, isContext: Bool)] {
    parsed(lines).compactMap { line in
      if case .userMessage(let text, let isContext) = line.record { return (text, isContext) }
      return nil
    }
  }

  /// A user message record as Codex writes it; `kinds` nil: no metadata at all.
  private func userLine(_ text: String, kinds: [String]?, at time: String = "2026-10-09T00:36:50.340Z") throws -> Data {
    var payload: [String: Any] = ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]
    if let kinds {
      payload["internal_chat_message_metadata_passthrough"] = ["turn_id": "t", "content_item_kinds": kinds]
    }
    return try JSONSerialization.data(withJSONObject: ["timestamp": time, "type": "response_item", "payload": payload])
  }

  private func isContext(_ text: String, kinds: [String]?) throws -> Bool {
    guard case .userMessage(_, let isContext) = CodexRolloutRecordParser.parse(line: try userLine(text, kinds: kinds)).record
    else { throw XCTSkip("not a user message") }
    return isContext
  }

  /// Session G's records — G1 (the owner's prompt sets a goal), then G2, the continuation — with G2's
  /// opening message changed by `opening` (nil: as recorded live) and `steers` right after it, followed
  /// as the App follows a rollout.
  private func sessionG(opening: ((inout [String: Any]) -> Void)? = nil, steers: [Data] = []) throws
    -> (signals: AgentPaneSignals, events: [PaneSignalEvent])
  {
    var lines = try C0b2Fixture.records(session: "G")
    let index = try XCTUnwrap(lines.lastIndex { C0b2Fixture.isMessage($0, role: "user") })
    if let opening { lines[index] = try C0b2Fixture.variant(lines[index], opening) }
    lines.insert(contentsOf: steers, at: index + 1)
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let text = lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
    try folder.write("rollout.jsonl", text)
    let pane = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "0.161.0", expectsStatusLine: false))
      .followingCLIFile(folder.path("rollout.jsonl")) { _ in Clock.at(1) }
      .watchingRecord(watch, markers: [nonce], since: Clock.at(0))
    return pane.draining(now: SignalTime.isoDate("2026-10-09T00:37:00.000Z")!)
  }

  private func prompts(_ events: [PaneSignalEvent]) -> [PanePrompt] {
    events.compactMap { if case .prompt(let prompt) = $0 { prompt } else { nil } }
  }

  /// G2's opening message, its objective holding a rotation nonce, as the template's text.
  private func objectiveWithNonce(_ fields: inout [String: Any]) {
    var payload = fields["payload"] as? [String: Any] ?? [:]
    payload["content"] = [[
      "type": "input_text",
      "text": "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.\n\nObjective: "
        + "CommandOS rotation \(nonce): write your handoff.\n</codex_internal_context>",
    ]]
    fields["payload"] = payload
  }

  // MARK: The record

  /// ⟲ Live 0.161.0: every `user.text` message is the owner's prompt, the environment context and G2's
  /// goal template are Codex's — the template gives no signal at all.
  func testTheLiveGoalTemplateIsCodexsAndEveryTypedPromptIsTheOwners() throws {
    let lines = try C0b2Fixture.records(session: "A") + C0b2Fixture.records(session: "G")
    let messages = userMessages(lines)
    let prompts = messages.filter { !$0.isContext }.map { String($0.text.prefix(24)) }
    XCTAssertEqual(prompts, [
      "CommandOS message c0b2a1", "CommandOS probe: count f", "CommandOS request 5e2c0b", "Run the shell command pw",
      "CommandOS probe: count f", "CommandOS probe: count f", "CommandOS probe: call th",
    ])
    let contexts = messages.filter(\.isContext).map { String($0.text.prefix(38)) }
    XCTAssertEqual(contexts, [
      "<environment_context>\n  <cwd><probe></", "<environment_context>\n  <cwd><probe></",
      "<environment_context>\n  <cwd><probe></", "<codex_internal_context source=\"goal\">",
    ])
    let continuation = parsed(try C0b2Fixture.records(session: "G", turns: ["G2"]))
    let signals = continuation.compactMap { $0.signal(generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))?.kind }
    XCTAssertFalse(signals.contains { if case .promptRecorded = $0 { true } else { false } }, "\(signals)")
  }

  /// ⟲ The kinds decide first: a message with only Codex's kinds is never a prompt, whatever its text;
  /// a prompt has only the user's parts, one of them text (an image beside it is still the user's).
  func testTheRecordsKindsDecideFirst() throws {
    XCTAssertTrue(try isContext("Continue toward the goal: CommandOS rotation \(nonce):", kinds: ["goal.internal_context"]))
    XCTAssertTrue(try isContext("hello", kinds: ["user.text", "goal.internal_context"]), "a part that is Codex's")
    XCTAssertTrue(try isContext("hello", kinds: ["unknown"]))
    XCTAssertFalse(try isContext("hello", kinds: ["user.text"]))
    XCTAssertFalse(try isContext("look at this", kinds: ["user.text", "user.image"]))
    XCTAssertFalse(try isContext("<environment_context> is the tag I mean", kinds: ["user.text"]), "the owner's own words")
    XCTAssertTrue(try isContext("<environment_context>\n</environment_context>", kinds: []), "no kinds: the text decides")
    XCTAssertFalse(try isContext("fix it", kinds: []))
  }

  /// ⟲ With no kinds, the text decides: a snake_case tag followed by `>` or a space — the
  /// `<codex_internal_context …>` family included (`source="goal"` live, `source="user_goal"` and the bare
  /// tag in the binary) — is Codex's; `<b>` and a tag mid-text stay the owner's.
  func testWithNoKindsTheTagFamilyIsCodexs() throws {
    for text in [
      "<codex_internal_context source=\"goal\">\nContinue working toward the active thread goal.",
      "<codex_internal_context source=\"user_goal\">\nx", "<codex_internal_context>\nx",
      "  <codex_internal_context\nsource=\"goal\">x", "<environment_context>\n</environment_context>",
      "<user_instructions>x", "# AGENTS.md instructions for /private/tmp/x",
    ] {
      XCTAssertTrue(try isContext(text, kinds: nil), text)
    }
    for text in ["<b> is bold", "fix the <div> layout", "<b>", "<>x", "< codex_internal_context>"] {
      XCTAssertFalse(try isContext(text, kinds: nil), text)
    }
  }

  /// ⟲ The product edge: an owner's `/goal` may write Codex's template with `source="user_goal"`. It is
  /// the owner's act, but no typed prompt — even under a `user.text` kind, the family is Codex's.
  func testTheInternalContextFamilyIsCodexsWhateverTheKindsSay() throws {
    XCTAssertTrue(try isContext("<codex_internal_context source=\"user_goal\">\nship it \(nonce)", kinds: ["user.text"]))
    XCTAssertTrue(try isContext("<codex_internal_context source=\"goal\">\nx", kinds: ["user.text"]))
  }

  // MARK: The pane

  /// ⟲ Through the pane, as recorded live: G1's prompt is the only prompt; G2 moves neither the prompt
  /// time nor the submission, and the pane sits at its prompt after G2's end.
  func testTheContinuationMovesNoPromptTime() throws {
    let (signals, events) = try sessionG()
    let found = prompts(events)
    XCTAssertEqual(found.count, 1, "\(found)")
    let g1Prompt = try XCTUnwrap(
      parsed(try C0b2Fixture.records(session: "G", turns: ["G1"])).last { line in
        if case .userMessage(_, false) = line.record { return true }
        return false
      }?.at)
    XCTAssertEqual(found.first?.at, g1Prompt)
    XCTAssertEqual(signals.machine.lastPromptSubmittedAt, g1Prompt)
    XCTAssertEqual(signals.machine.lastSubmission?.at, g1Prompt)
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
  }

  /// ⟲ The objective repeats a nonce: the continuation never confirms a write or a rotation that
  /// watches for it.
  func testAnObjectivesNonceConfirmsNoWrite() throws {
    let (signals, events) = try sessionG(opening: objectiveWithNonce)
    XCTAssertFalse(prompts(events).contains { $0.markers.contains(nonce) }, "\(prompts(events))")
    XCTAssertNil(signals.recordedAt(watch), "the continuation confirmed the nonce")
  }

  /// ⟲ A continuation's opening message is Codex's even when its record has no kinds and its text no
  /// known tag (`root_turn_id` ≠ `turn_id` marks the turn); an owner's steer after it is a prompt.
  func testAContinuationsOpeningIsNeverAPromptEvenUnmarked() throws {
    let steer = try userLine("CommandOS message 1a2b3c4d5e6f7a8b from someone: hi", kinds: ["user.text"], at: "2026-10-09T00:36:51.000Z")
    let unmarked = "Continue working toward the goal. CommandOS rotation \(nonce): write your handoff."
    let (signals, events) = try sessionG(
      opening: { fields in
        var payload = fields["payload"] as? [String: Any] ?? [:]
        payload["content"] = [["type": "input_text", "text": unmarked]]
        payload["internal_chat_message_metadata_passthrough"] = nil
        fields["payload"] = payload
      }, steers: [steer])
    let markers = prompts(events).map(\.markers)
    XCTAssertFalse(markers.contains { $0.contains(nonce) }, "\(markers)")
    XCTAssertNil(signals.recordedAt(watch), "the continuation confirmed the nonce")
    XCTAssertTrue(markers.contains(["1a2b3c4d5e6f7a8b"]), "the steer after it is the owner's: \(markers)")
  }

  /// `task_started.root_turn_id`: the turn's own id, except in G2, whose root is G1.
  func testTheContinuationsRootIsTheTurnItFollows() throws {
    let starts = parsed(try C0b2Fixture.records(session: "G")).compactMap { line -> (String?, String?)? in
      if case .turnStarted(let id, _, let root) = line.record { return (id, root) }
      return nil
    }
    XCTAssertEqual(starts.count, 2)
    XCTAssertEqual(starts[0].0, starts[0].1)
    XCTAssertEqual(starts[1].1, starts[0].0)
    XCTAssertNotEqual(starts[1].0, starts[1].1)
  }
}
