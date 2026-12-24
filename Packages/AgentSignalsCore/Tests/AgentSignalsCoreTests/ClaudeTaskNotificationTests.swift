import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// V1h delta 1 (Claude Code 2.1.295, `docs/evidence/v1-headless-claude-2026-10-08.md` V2): when a
/// background task finishes, Claude starts a turn by itself and fires `UserPromptSubmit` with a prompt
/// that starts `<task-notification>` — no key pressed. That turn is work, but no one's prompt: it never
/// moves the prompt time, never takes the owner's Enter and is never proven the owner's. The rotation's
/// look at the predecessor sees it as a turn Claude started on its own.
final class ClaudeTaskNotificationTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// The live 2.1.295 stdin of `event` (`claude/v1h-hook-stdin-2.1.295.jsonl`, the evidence's own copy).
  private func liveStdin(_ event: String, occurrence: Int = 0) throws -> Data {
    let matches = try Fixture.lines("claude/v1h-hook-stdin-2.1.295.jsonl").compactMap { raw -> Data? in
      guard let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
        object["event"] as? String == event, let stdin = object["stdin"]
      else { return nil }
      return try JSONSerialization.data(withJSONObject: stdin)
    }
    guard matches.indices.contains(occurrence) else { throw Fixture.FixtureError.missing(event) }
    return matches[occurrence]
  }

  /// `stdin` projected by the helper's code and read back by the app's code.
  private func hook(_ stdin: Data, at seconds: TimeInterval = 1) throws -> ClaudeHookEvent {
    let line = ClaudeHookProjection.line(stdin: stdin, event: "UserPromptSubmit", agent: testAgent, generation: 1, at: Clock.at(seconds))
    guard case .hook(let hook) = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount).read(line: line)
    else { throw Fixture.FixtureError.missing("a hook line") }
    return hook
  }

  // MARK: The projection

  /// ⟲ The live completion turn's `UserPromptSubmit` reads as a turn Claude started on its own; the live
  /// slash command's, typed, stays a prompt submission. Its prompt body is never spooled.
  func testTheLiveTaskNotificationIsAnAutomaticPrompt() throws {
    let notification = try liveStdin("UserPromptSubmit", occurrence: 1)
    let automatic = try hook(notification)
    XCTAssertEqual(automatic.signal.kind, .automaticPrompt(promptID: "00000000-0000-4000-8000-000000000004"))
    let line = ClaudeHookProjection.line(stdin: notification, event: "UserPromptSubmit", agent: testAgent, generation: 1, at: Clock.at(1))
    XCTAssertFalse(String(decoding: line, as: UTF8.self).contains("task-id"), "the prompt body was spooled")

    let typed = try hook(try liveStdin("UserPromptSubmit", occurrence: 0))
    XCTAssertEqual(typed.signal.kind, .promptSubmitted(promptID: "00000000-0000-4000-8000-000000000003", markers: []))
  }

  private func promptStdin(_ prompt: String, id: String = "p1") throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "hook_event_name": "UserPromptSubmit", "session_id": "s1", "transcript_path": "/private/tmp/t.jsonl",
      "prompt_id": id, "prompt": prompt,
    ])
  }

  /// ⟲ review-cl1b LOW-1: only Claude's own notification shape is automatic (the 2.1.295 binary's builder:
  /// the tag, its first child element on a new line or right after it, the closing tag, maybe text after
  /// it). An owner's prompt that only starts with the tag — or mentions it later — is the owner's own.
  func testOnlyClaudesNotificationShapeIsAutomatic() throws {
    let automatic = [
      "\n<task-notification>\n<status>completed</status>\n<summary>Background command \"x\" completed</summary>\n</task-notification>",
      "<task-notification><status>completed</status><summary>2 background commands completed</summary></task-notification>",
      "<task-notification>\n<task-id>b1</task-id>\n<summary>still running</summary>\n</task-notification>\nThis is a check-in, not a completion.",
      "<task-notification>\n<summary>3 background agents</summary>\n<status>completed</status>\n</task-notification>",
    ]
    for prompt in automatic {
      XCTAssertEqual(try hook(try promptStdin(prompt)).signal.kind, .automaticPrompt(promptID: "p1"), prompt)
    }
    let typed = [
      "<task-notification> what does this tag mean?",
      "<task-notification>\n<status>completed</status>",
      "<task-notification>\n<my-own-tag>x</my-own-tag>\n</task-notification>",
      "why did <task-notification> show up?",
    ]
    for prompt in typed {
      XCTAssertEqual(try hook(try promptStdin(prompt)).signal.kind, .promptSubmitted(promptID: "p1", markers: []), prompt)
    }
  }

  /// ⟲ review-cl1b LOW-1 end to end: the owner types a prompt that starts with the tag and presses Enter.
  /// It is the owner's proven prompt and takes that Enter: after its turn nothing holds as unseen. Its Enter
  /// waits for its transcript record (V1j's typed shape, ~0.1 s after its hook), which says a person typed it.
  func testAnOwnerPromptStartingWithTheTagIsTheOwners() throws {
    let folder = try folder()
    try spoolHook(folder, "SessionStart", at: 1, ["source": "startup"])
    try spoolHook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"])
    try spoolHook(folder, "Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "hello"])
    var signals = paneSignals(folder).draining(now: Clock.at(4)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(10))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(10.5))
    try spoolHook(folder, "UserPromptSubmit", at: 10.6, ["prompt_id": "p1", "prompt": "<task-notification> what does this tag mean?"])
    let record = #"{"type": "user", "promptId": "p1", "promptSource": "typed", "origin": {"kind": "human"}, "turnOrigin": "human", "timestamp": "2026-10-07T22:43:30.580Z", "message": {"role": "user", "content": "<task-notification> what does this tag mean?"}}"#
    try folder.write("transcript.jsonl", record + "\n")
    let drained = signals.draining(now: Clock.at(11))
    XCTAssertEqual(drained.events.compactMap(\.ownerProvenPromptID), ["p1", "p1"], "its line's prompt event and its record's")
    try spoolHook(folder, "Stop", at: 15, ["prompt_id": "p1", "last_assistant_message": "it is a tag"])
    signals = drained.signals.draining(now: Clock.at(16)).signals
    XCTAssertNil(signals.machine.unsentInput(now: Clock.at(30)))
    XCTAssertFalse(signals.machine.injectionVerdict(for: .message, now: Clock.at(30), context: openContext()).holds.contains(.unseenEnter))
  }

  // MARK: The input state machine

  /// The live V2 sequence on a Claude machine: the owner's background-task prompt and its `Stop` with a
  /// task still running, then — no key pressed — the completion turn, its tool and its `Stop`.
  private func liveSequence(enterAt enter: TimeInterval?) -> AgentInputStateMachine {
    var machine = AgentInputStateMachine.claudeAtPrompt().applying([
      signal(.promptSubmitted(promptID: "p-bg", markers: []), at: 13.02),
      signal(.toolStarted(name: "Bash"), at: 13.86),
      signal(.turnEnded(TurnEnd(promptID: "p-bg", replyHead: "started", replyLength: 7, backgroundTaskCount: 1)), at: 17.74),
    ])
    if let enter {
      // The owner accepts a completion (a key, then Enter) just before the task finishes: no prompt goes in.
      machine = machine.recordingUserInput(at: Clock.at(enter - 0.3), isSubmitKey: false)
      machine = machine.recordingUserInput(at: Clock.at(enter), isSubmitKey: true)
    }
    return machine.applying([signal(.automaticPrompt(promptID: "p-tn"), at: 21.07)])
  }

  /// ⟲ The completion turn is work: the pane holds as working, and a write waits.
  func testTheCompletionTurnIsWork() {
    let machine = liveSequence(enterAt: nil)
    XCTAssertEqual(machine.state, .working)
    XCTAssertTrue(machine.injectionVerdict(for: .message, now: Clock.at(22), context: openContext()).holds.contains(.agentWorking))
  }

  /// ⟲ It is no prompt submission: the prompt time and the last submission stay the owner's last prompt.
  func testTheCompletionTurnMovesNoPromptTime() {
    let machine = liveSequence(enterAt: nil)
    XCTAssertEqual(machine.lastPromptSubmittedAt, Clock.at(13.02))
    XCTAssertEqual(machine.lastSubmission, PromptSubmission(at: Clock.at(13.02), userEnterAt: nil))
  }

  /// ⟲ review-i1b B13: it never takes the owner's pending Enter. That Enter sent nothing CommandOS saw,
  /// so once its window passed it holds as an unseen Enter — it is never "sent" by the completion turn.
  func testTheCompletionTurnTakesNoEnter() {
    let ended = liveSequence(enterAt: 20.9).applying([
      signal(.toolStarted(name: "Read"), at: 22.56),
      signal(.turnEnded(TurnEnd(promptID: "p-tn", replyHead: "done", replyLength: 4)), at: 23.35),
    ])
    let now = Clock.at(40)
    XCTAssertEqual(ended.unsentInput(now: now), .unseenEnter)
    XCTAssertTrue(ended.injectionVerdict(for: .message, now: now, context: openContext()).holds.contains(.unseenEnter))
  }

  /// ⟲ The rotation's look (C0b2 R5's for Codex): Claude's completion turn runs as a turn Claude started
  /// on its own, through its tool and a dialog; its `Stop` settles it. The owner's own Claude turn is no
  /// such turn: it runs as any open turn does (review-rot4), and A9 stops a rotation for that one in its own
  /// words.
  func testTheLookSeesTheCompletionTurnRunning() {
    let running = liveSequence(enterAt: nil)
    XCTAssertEqual(running.turnSettle(now: Clock.at(22)), .backgroundTaskTurnRunning)
    let atDialog = running.applying([signal(.permissionRequested(tool: "Bash"), at: 22)])
    XCTAssertEqual(atDialog.turnSettle(now: Clock.at(23)), .backgroundTaskTurnRunning)
    let ended = running.applying([signal(.turnEnded(TurnEnd(promptID: "p-tn")), at: 23.35)])
    XCTAssertEqual(ended.turnSettle(now: Clock.at(23.4)), .settled)

    let typed = AgentInputStateMachine.claudeAtPrompt().applying([signal(promptIn, at: 6)])
    XCTAssertEqual(typed.turnSettle(now: Clock.at(7)), .turnRunning)
    let afterCompletion = ended.applying([signal(promptIn, at: 30)])
    XCTAssertEqual(afterCompletion.turnSettle(now: Clock.at(31)), .turnRunning, "the owner's next turn is his own")
    // The owner's `/compact` fires no `UserPromptSubmit` (V2): the completion turn's end closed that turn.
    let compacting = ended.applying([signal(.compactionStarted, at: 30)])
    XCTAssertEqual(compacting.turnSettle(now: Clock.at(31)), .turnRunning, "the owner's /compact is his own")
  }

  /// ⟲ review-cl1b LOW-3: the owner's prompt lands while the completion turn is open — its `Stop` lost, or
  /// the owner's prompt steered in mid-turn. The open turn is the owner's from then on: the look no longer
  /// reads a turn Claude started on its own, only a turn that runs (A9 stops a rotation for the owner's prompt
  /// itself).
  func testAnOwnerPromptDuringTheCompletionTurnMakesTheTurnTheOwners() {
    let running = liveSequence(enterAt: nil).applying([signal(.toolStarted(name: "Read"), at: 22.56)])
    XCTAssertEqual(running.turnSettle(now: Clock.at(23)), .backgroundTaskTurnRunning)
    let steered = running.applying([signal(promptIn, at: 23.1)])
    XCTAssertEqual(steered.turnSettle(now: Clock.at(23.2)), .turnRunning)
    XCTAssertEqual(steered.state, .working, "the turn still runs")
  }

  // MARK: The owner's prompt proof (§16)

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    return folder
  }

  private func paneSignals(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.295", expectsStatusLine: true))
  }

  private func append(_ folder: TempFolder, _ stdin: Data, event: String, at seconds: TimeInterval) throws {
    let line = ClaudeHookProjection.line(stdin: stdin, event: event, agent: testAgent, generation: 1, at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func spoolHook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    try append(folder, try JSONSerialization.data(withJSONObject: stdin), event: event, at: seconds)
  }

  /// ⟲ The owner types and presses Enter; the live completion turn's `UserPromptSubmit` lands first, then
  /// the owner's own. Only the owner's is proven his (the loop guard starts over for it alone); the
  /// completion turn is never proven anyone's. (The owner's line comes 1.6 s after its Enter, queued behind
  /// the completion turn: its match waits for its transcript record, which says a person typed it — V1j
  /// delta 1 — and then both its hook line and its record are proven his.)
  func testTheCompletionTurnIsNeverProvenTheOwners() throws {
    let folder = try folder()
    try spoolHook(folder, "SessionStart", at: 1, ["source": "startup"])
    try spoolHook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "start a background task"])
    try spoolHook(folder, "Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "started", "background_tasks": [["id": "t1"]]])
    var signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.295", expectsStatusLine: true))
    signals = signals.draining(now: Clock.at(4)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(10))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(10.5))
    try append(folder, try liveStdin("UserPromptSubmit", occurrence: 1), event: "UserPromptSubmit", at: 10.6)
    try spoolHook(folder, "Stop", at: 12, ["prompt_id": "p-tn", "last_assistant_message": "done"])
    try spoolHook(folder, "UserPromptSubmit", at: 12.1, ["prompt_id": "p1", "prompt": "now the real question"])
    let record = #"{"type": "user", "promptId": "p1", "promptSource": "typed", "origin": {"kind": "human"}, "turnOrigin": "human", "timestamp": "2026-10-07T22:43:32.070Z", "message": {"role": "user", "content": "now the real question"}}"#
    try folder.write("transcript.jsonl", record + "\n")

    let prompts = signals.draining(now: Clock.at(13)).events.compactMap { event -> PanePrompt? in
      if case .prompt(let prompt) = event { prompt } else { nil }
    }
    XCTAssertEqual(prompts.map(\.promptID), ["p1", "p1"], "the completion turn is no prompt anyone typed")
    XCTAssertEqual(prompts.map(\.source), [.hook, .transcript])
    XCTAssertEqual(prompts.map(\.isOwnerProven), [true, true])
  }
}

/// V1h delta 6 (Claude Code 2.1.295, V2 `/clear`): `/clear` ends the session (`SessionEnd`, reason
/// `clear`) and starts a new one 56 ms later (`SessionStart`, source `clear`, a new session id). The pane's
/// CLI never stopped, so no fold may read the first one as its exit — a drain between the two would show
/// "ended" to every consumer of the state (the rotation's turn watch ends the generation for good).
final class ClaudeClearTests: XCTestCase {
  /// The live 2.1.295 stdin of `event` (`claude/v1h-hook-stdin-2.1.295.jsonl`).
  private func liveSignal(_ event: String, occurrence: Int = 0, at seconds: TimeInterval) throws -> AgentSignal {
    let stdin = try XCTUnwrap(
      try Fixture.lines("claude/v1h-hook-stdin-2.1.295.jsonl").compactMap { raw -> Data? in
        guard let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
          object["event"] as? String == event, let stdin = object["stdin"]
        else { return nil }
        return try JSONSerialization.data(withJSONObject: stdin)
      }.dropFirst(occurrence).first)
    let line = ClaudeHookProjection.line(stdin: stdin, event: event, agent: testAgent, generation: 1, at: Clock.at(seconds))
    guard case .hook(let hook) = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount).read(line: line)
    else { throw Fixture.FixtureError.missing(event) }
    return hook.signal
  }

  /// ⟲ Right after `SessionEnd(clear)` the pane holds as restarted, never as ended; `SessionStart(clear)`
  /// keeps it there until the next turn end.
  func testClearIsNeverAnExit() throws {
    let cleared = AgentInputStateMachine.claudeAtPrompt().applying([try liveSignal("SessionEnd", at: 48.401)])
    XCTAssertNotEqual(cleared.state, .exited)
    XCTAssertEqual(cleared.state, .unknown(InjectionHold.sessionRestarted.text))
    XCTAssertTrue(cleared.injectionVerdict(for: .message, now: Clock.at(48.42), context: openContext()).holds.contains(.sessionRestarted))
    let restarted = cleared.applying([try liveSignal("SessionStart", occurrence: 2, at: 48.457)])
    XCTAssertEqual(restarted.state, .unknown(InjectionHold.sessionRestarted.text))
  }

  /// Any other `SessionEnd` — the live `prompt_input_exit` — is the exit it always was.
  func testAnyOtherSessionEndIsAnExit() throws {
    let ended = AgentInputStateMachine.claudeAtPrompt().applying([try liveSignal("SessionEnd", occurrence: 1, at: 111.971)])
    XCTAssertEqual(ended.state, .exited)
  }
}

extension PaneSignalEvent {
  /// The prompt id of a recorded prompt proven the owner's; nil for any other event.
  fileprivate var ownerProvenPromptID: String? {
    guard case .prompt(let prompt) = self, prompt.isOwnerProven else { return nil }
    return prompt.promptID
  }
}
