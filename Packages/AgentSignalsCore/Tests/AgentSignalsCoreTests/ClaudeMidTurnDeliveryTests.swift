import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// V1i N(b) (Claude Code 2.1.295, `docs/evidence/v1i-claude-paste-chars-2026-10-09.md`, session `merge`):
/// a prompt the owner types while Claude works fires its `UserPromptSubmit` at once (25 ms after the
/// Enter), and a background task's notification fires its own at the next tool boundary. Neither starts a
/// turn: both are folded into the running turn, which ends with ONE `Stop` whose reply answered the
/// owner. The transcript has no `user` record for either, only `attachment` records of type
/// `queued_command` (`transcript-n-records.jsonl`).
final class ClaudeMidTurnDeliveryTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  /// The two `queued_command` records of `merge`, as the evidence has them (its `session` key dropped,
  /// the rendered system reminder cut short).
  private static let absorbedNotification = #"{"type": "attachment", "isSidechain": false, "attachment": {"type": "queued_command", "prompt": "<task-notification>\n<task-id>taskFAKE2</task-id>\n<tool-use-id>toolu_FAKE2</tool-use-id>\n<status>completed</status>\n<summary>Background command \"Background sleep then echo marker\" completed (exit code 0)</summary>\n</task-notification>", "source_uuid": "00000000-0000-4000-8000-000000001102", "delivery_id": "00000000-0000-4000-8000-000000001103", "commandMode": "task-notification", "origin": {"kind": "task-notification", "producer": "session-task"}, "runId": "runFAKE1", "timestamp": "2026-10-09T15:50:40.335Z"}, "renderedRole": "system", "timestamp": "2026-10-09T15:50:40.335Z"}"#
  private static let absorbedOwnerPrompt = #"{"type": "attachment", "isSidechain": false, "attachment": {"type": "queued_command", "prompt": "v1i owner prompt typed while busy. Reply with exactly: owner-ok", "source_uuid": "00000000-0000-4000-8000-000000001104", "delivery_id": "00000000-0000-4000-8000-000000001105", "commandMode": "prompt", "origin": {"kind": "human"}, "timestamp": "2026-10-09T15:50:41.164Z", "humanTurn": true}, "renderedRole": "system", "renderedInHumanTurn": null, "timestamp": "2026-10-09T15:50:41.164Z"}"#

  private static func parse(_ line: String) -> ClaudeTranscriptRecord {
    ClaudeTranscriptParser.parse(line: Data(line.utf8))
  }

  // MARK: The transcript

  /// ⟲ A `queued_command` record is a prompt folded into the running turn — the owner's or a notification
  /// — never a prompt that starts one: its signal says the turn took it in. Any other attachment is no
  /// prompt; a record with only `commandMode` "task-notification" is a notification, as Claude reads it.
  func testTheParserReadsAPromptFoldedIntoTheTurn() {
    let notification = Self.parse(Self.absorbedNotification)
    guard case .queuedCommand(let automatic) = notification else { return XCTFail("\(notification)") }
    XCTAssertTrue(automatic.isTaskNotification)
    XCTAssertEqual(
      notification.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind,
      .promptAbsorbed(isAutomatic: true))
    let owner = Self.parse(Self.absorbedOwnerPrompt)
    guard case .queuedCommand(let typed) = owner else { return XCTFail("\(owner)") }
    XCTAssertEqual(typed.origin, "human")
    XCTAssertEqual(typed.text, "v1i owner prompt typed while busy. Reply with exactly: owner-ok")
    XCTAssertEqual(
      owner.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind,
      .promptAbsorbed(isAutomatic: false))

    XCTAssertEqual(Self.parse(#"{"type": "attachment", "attachment": {"type": "edited_text_file"}}"#), .other(type: "attachment"))
    let modeOnly = Self.parse(#"{"type": "attachment", "attachment": {"type": "queued_command", "prompt": "x", "commandMode": "task-notification"}}"#)
    guard case .queuedCommand(let byMode) = modeOnly else { return XCTFail("\(modeOnly)") }
    XCTAssertTrue(byMode.isTaskNotification)
  }

  /// ⟲ review-cl1b final INFO: a `queued_command` record with no time of its own is stamped when it was
  /// read, and says so — nothing that goes by time may take it as news (a paste's Enter, a rotation's A9) —
  /// as LOW-a's untimed completion record stands in for nothing. One with its time keeps it.
  func testAFoldedInPromptRecordWithNoTimeOfItsOwnSaysSo() {
    let untimed = Self.absorbedOwnerPrompt
      .replacingOccurrences(of: #", "timestamp": "2026-10-09T15:50:41.164Z""#, with: "")
    XCTAssertFalse(untimed.contains("timestamp"))
    let readAt = Clock.at(99)
    let unstamped = Self.parse(untimed).signal(generation: 1, subscription: .claudePersonal, receivedAt: readAt)
    XCTAssertEqual(unstamped?.kind, .promptAbsorbed(isAutomatic: false, isStamped: false))
    XCTAssertEqual(unstamped?.at, readAt)

    let stamped = Self.parse(Self.absorbedOwnerPrompt).signal(generation: 1, subscription: .claudePersonal, receivedAt: readAt)
    XCTAssertEqual(stamped?.kind, .promptAbsorbed(isAutomatic: false, isStamped: true))
    XCTAssertEqual(stamped?.at, SignalTime.isoDate("2026-10-09T15:50:41.164Z"))
  }

  /// ⟲ A transcript turn that took in a prompt while it ran says so: its final reply may answer that one.
  func testATurnThatTookInAPromptSaysSo() throws {
    func turn(_ lines: [String]) -> ClaudeTurn? {
      var assembler = ClaudeTurnAssembler()
      var turn: ClaudeTurn?
      for line in lines {
        let step = assembler.adding(Self.parse(line))
        assembler = step.assembler
        turn = step.turn ?? turn
      }
      return turn
    }
    let prompt = #"{"type": "user", "promptId": "p0", "message": {"role": "user", "content": "start"}}"#
    let reply = #"{"type": "assistant", "message": {"id": "m1", "content": [{"type": "text", "text": "owner-ok"}]}}"#
    let end = #"{"type": "system", "subtype": "turn_duration"}"#
    XCTAssertEqual(turn([prompt, Self.absorbedOwnerPrompt, reply, end])?.absorbedInputs, 1)
    XCTAssertEqual(turn([prompt, reply, end])?.absorbedInputs, 0)
  }

  // MARK: The pane (the live `merge` timeline)

  private func hook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func mergePane(_ folder: TempFolder) throws -> AgentPaneSignals {
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    try hook(folder, "SessionStart", at: 0.555, ["source": "startup"])
    return AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.295", expectsStatusLine: true)
    ).draining(now: Clock.at(1)).signals
  }

  /// ⟲ (V1i delta 3, V1j delta 2) The live `merge` timeline with Claude's real ids: a turn has ONE prompt id
  /// (`prompt_id` is per turn, V1j), so the owner's prompt typed while Claude works, the notification's
  /// `UserPromptSubmit` and the `Stop` all carry the running turn's p0. The owner's prompt takes the owner's
  /// Enter at once (25 ms later, mid-turn: proven his, nothing left unsent) and starts no turn; the
  /// notification starts none either, but marks the turn as one Claude also works on — read as running,
  /// never settled, until the turn ends. ONE `Stop` ends it all: the pane is at its prompt, the look is
  /// settled, and the owner's `/compact` after it is his own — nothing waits for a second `Stop`.
  func testAPromptTypedWhileBusyAndANotificationNeedOneStop() throws {
    let folder = try TempFolder()
    folders.append(folder)
    var signals = try mergePane(folder)
    try hook(folder, "UserPromptSubmit", at: 3.639, ["prompt_id": "p0", "prompt": "v1i merge probe"])
    try hook(folder, "PreToolUse", at: 9.783, ["tool_name": "Bash"])
    signals = signals.draining(now: Clock.at(10)).signals

    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(12.5))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(12.828))
    try hook(folder, "UserPromptSubmit", at: 12.853, ["prompt_id": "p0", "prompt": "v1i owner prompt typed while busy."])
    let owner = signals.draining(now: Clock.at(13))
    signals = owner.signals
    let proven = owner.events.compactMap { event -> String? in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
    XCTAssertEqual(proven, ["p0"], "the owner's mid-turn prompt took his Enter")
    XCTAssertEqual(signals.machine.state, .working)
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(13)), .turnRunning, "the owner's own turn")

    try hook(folder, "PostToolUse", at: 17.904, ["tool_name": "Bash"])
    try hook(folder, "UserPromptSubmit", at: 17.948, ["prompt_id": "p0", "prompt": Self.notificationPrompt])
    let notified = signals.draining(now: Clock.at(18))
    signals = notified.signals
    let notifications = notified.events.filter { event in
      guard case .signal(let signal) = event else { return false }
      return signal.at == Clock.at(17.948)
    }
    XCTAssertFalse(notifications.isEmpty, "the notification is Claude's own work in the turn")
    XCTAssertEqual(signals.machine.state, .working)
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(18.1)), .backgroundTaskTurnRunning)

    try hook(folder, "Stop", at: 19.612, ["prompt_id": "p0", "last_assistant_message": "owner-ok", "background_tasks": []])
    try folder.append(
      "transcript.jsonl",
      Self.absorbedNotification + "\n" + Self.absorbedOwnerPrompt + "\n" + turnDurationLine(at: Clock.at(19.692)))
    let ended = signals.draining(now: Clock.at(20))
    signals = ended.signals
    let absorbed = ended.events.compactMap { event -> AgentSignal.Kind? in
      guard case .signal(let signal) = event, case .promptAbsorbed = signal.kind else { return nil }
      return signal.kind
    }
    XCTAssertEqual(absorbed, [.promptAbsorbed(isAutomatic: true), .promptAbsorbed(isAutomatic: false)])
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(20)), .settled)
    XCTAssertNil(signals.machine.unsentInput(now: Clock.at(40)), "the owner's Enter was taken")

    try hook(folder, "PreCompact", at: 30, ["trigger": "manual"])
    signals = signals.draining(now: Clock.at(31)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(31)), .turnRunning, "the owner's /compact is his own")
  }

  /// ⟲ V1j delta 2: a prompt delivered mid-turn carries the turn's prompt id, but it has no transcript
  /// record of its own (a `queued_command`, V1i). The only record with that id is the turn's own prompt's:
  /// it takes that prompt's proof, never the mid-turn one's. Here CommandOS typed the turn's prompt (no
  /// Enter of the owner's took it) and the owner typed while it ran: the record is not the owner's.
  func testATurnsRecordKeepsItsOwnPromptsProof() throws {
    let folder = try TempFolder()
    folders.append(folder)
    var signals = try mergePane(folder)
    signals = signals.notingAutomationWrite(at: Clock.at(3.5))
    try hook(folder, "UserPromptSubmit", at: 3.639, ["prompt_id": "p0", "prompt": "commandos wrote this"])
    try hook(folder, "PreToolUse", at: 9.783, ["tool_name": "Bash"])
    signals = signals.draining(now: Clock.at(10)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(12.5))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(12.828))
    try hook(folder, "UserPromptSubmit", at: 12.853, ["prompt_id": "p0", "prompt": "v1i owner prompt typed while busy."])
    signals = signals.draining(now: Clock.at(13)).signals

    let record = #"{"type": "user", "promptId": "p0", "promptSource": "typed", "origin": {"kind": "human"}, "turnOrigin": "human", "timestamp": "2026-10-07T22:43:23.610Z", "message": {"role": "user", "content": "commandos wrote this"}}"#
    try folder.append("transcript.jsonl", record + "\n")
    let read = signals.draining(now: Clock.at(14))
    let recorded = read.events.compactMap { event -> PanePrompt? in
      guard case .prompt(let prompt) = event, prompt.source == .transcript else { return nil }
      return prompt
    }
    XCTAssertEqual(recorded.map(\.promptID), ["p0"])
    XCTAssertEqual(recorded.map(\.isOwnerProven), [false], "the turn's own prompt was CommandOS's")
  }

  private static let notificationPrompt =
    "<task-notification>\n<task-id>taskFAKE2</task-id>\n<tool-use-id>toolu_FAKE2</tool-use-id>\n<status>completed</status>\n<summary>Background command \"Background sleep then echo marker\" completed (exit code 0)</summary>\n</task-notification>"
}
