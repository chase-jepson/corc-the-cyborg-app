import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-cl1b LOW-2 and LOW-1: Claude's transcript names who submitted each prompt (V1h V2,
/// `docs/evidence/v1-headless-claude/transcript-user-records.jsonl`): a background task's completion turn
/// is `promptSource` "system", `origin.kind` "task-notification"; a typed prompt is "typed", `origin.kind`
/// "human". When the completion turn's `UserPromptSubmit` line is lost (the hook helper's 200 ms deadline),
/// its transcript record still shows the turn starting on its own — counted once when both arrive. And a
/// prompt the hook read as a notification is the owner's after all when its record says a person typed it.
final class ClaudeTranscriptOriginTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
  }

  private func pane(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.295", expectsStatusLine: true))
  }

  private func hook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
    // Claude writes `turn_duration` after a turn's final `Stop`: the word that the turn ended (V1l R1).
    if event == "Stop" { try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(seconds))) }
  }

  private static let notification =
    "<task-notification>\n<task-id>taskFAKE1</task-id>\n<tool-use-id>toolu_FAKE01</tool-use-id>\n<status>completed</status>\n<summary>Background command \"Run sleep then echo in background\" completed (exit code 0)</summary>\n</task-notification>"

  private static func stamp(_ seconds: TimeInterval) -> String {
    Clock.at(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
  }

  /// A transcript user record with the live 2.1.295 shape. `source`/`origin`: the record's `promptSource`
  /// and `origin.kind` (left out when nil).
  private static func userRecord(
    _ text: String, promptID: String, at seconds: TimeInterval, source: String?, origin: String?
  ) throws -> String {
    var record: [String: Any] = [
      "type": "user", "isSidechain": false, "promptId": promptID, "message": ["role": "user", "content": text],
      "timestamp": stamp(seconds),
    ]
    if let source { record["promptSource"] = source }
    if origin == "task-notification" {
      record["origin"] = ["kind": "task-notification", "producer": "session-task", "runId": "run-FAKE"]
    } else if let origin {
      record["origin"] = ["kind": origin]
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }

  private func completionRecord(at seconds: TimeInterval = 21.07) throws -> String {
    try Self.userRecord(Self.notification, promptID: "p-tn", at: seconds, source: "system", origin: "task-notification")
  }

  /// The live V2 start: the owner's background-task prompt and its `Stop` with the task still running.
  private func startedBackgroundTask(_ folder: TempFolder) throws -> AgentPaneSignals {
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 13.02, ["prompt_id": "p-bg", "prompt": "run it in the background"])
    try folder.append(
      "transcript.jsonl", try Self.userRecord("run it in the background", promptID: "p-bg", at: 13.02, source: "typed", origin: "human"))
    try hook(folder, "Stop", at: 17.74, ["prompt_id": "p-bg", "last_assistant_message": "started", "background_tasks": [["id": "t1"]]])
    return pane(folder).draining(now: Clock.at(18)).signals
  }

  private func automaticStarts(_ events: [PaneSignalEvent]) -> [AgentSignal.Kind] {
    events.compactMap { event in
      guard case .signal(let signal) = event else { return nil }
      switch signal.kind {
      case .automaticPrompt, .automaticPromptRecorded: return signal.kind
      default: return nil
      }
    }
  }

  private func promptIDs(_ events: [PaneSignalEvent]) -> [String?] {
    events.compactMap { if case .prompt(let prompt) = $0 { prompt.promptID } else { nil } }
  }

  // MARK: The parser

  /// ⟲ The live records: the completion turn's record is Claude's own, the typed prompt's a person's.
  func testTheParserReadsWhoSubmittedAPrompt() throws {
    let completion = ClaudeTranscriptParser.parse(line: Data(try completionRecord().utf8))
    guard case .userPrompt(let automatic) = completion else { return XCTFail("\(completion)") }
    XCTAssertTrue(automatic.isTaskNotification)
    XCTAssertFalse(automatic.isPersonTyped)
    XCTAssertEqual(
      completion.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(30))?.kind,
      .automaticPromptRecorded(promptID: "p-tn"))

    let typed = ClaudeTranscriptParser.parse(
      line: Data(try Self.userRecord("hi 1a2b3c4d", promptID: "p1", at: 2, source: "typed", origin: "human").utf8))
    guard case .userPrompt(let person) = typed else { return XCTFail("\(typed)") }
    XCTAssertFalse(person.isTaskNotification)
    XCTAssertTrue(person.isPersonTyped)
    XCTAssertEqual(typed.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(30))?.kind, .promptRecorded(markers: ["1a2b3c4d"]))

    let noOrigin = ClaudeTranscriptParser.parse(line: Data(try Self.userRecord("hi", promptID: "p2", at: 2, source: nil, origin: nil).utf8))
    guard case .userPrompt(let unknown) = noOrigin else { return XCTFail("\(noOrigin)") }
    XCTAssertFalse(unknown.isTaskNotification)
    XCTAssertFalse(unknown.isPersonTyped, "no origin: nobody is known to have typed it")
  }

  // MARK: The completion turn's hook line lost (LOW-2)

  /// ⟲ The completion turn's `UserPromptSubmit` line is lost; its transcript record is read while the turn
  /// runs: the turn is work Claude started on its own — the rotation's look and A9 see it — and no prompt.
  func testALostCompletionHookLineFallsBackToTheTranscript() throws {
    let folder = try folder()
    var signals = try startedBackgroundTask(folder)
    try folder.append("transcript.jsonl", try completionRecord())
    let step = signals.draining(now: Clock.at(21.5))
    signals = step.signals
    XCTAssertEqual(automaticStarts(step.events), [.automaticPromptRecorded(promptID: "p-tn")])
    XCTAssertEqual(promptIDs(step.events), [], "a completion turn is no prompt anyone typed")
    XCTAssertEqual(signals.machine.state, .working)
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(21.6)), .backgroundTaskTurnRunning)
    XCTAssertEqual(signals.machine.lastPromptSubmittedAt?.timeIntervalSince(Clock.at(13.02)) ?? 1, 0, accuracy: 0.001, "it moves no prompt time")

    try hook(folder, "Stop", at: 23.35, ["prompt_id": "p-tn", "last_assistant_message": "done"])
    signals = signals.draining(now: Clock.at(24)).signals
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(24)), .settled)
  }

  /// ⟲ The record is read only after the completion turn's `Stop` (one drain reads both, the spool first):
  /// it never reopens that turn — the pane stays at its prompt — but A9 still hears the turn started.
  func testALateTranscriptRecordNeverReopensItsTurn() throws {
    let folder = try folder()
    var signals = try startedBackgroundTask(folder)
    try hook(folder, "PreToolUse", at: 22.56, ["tool_name": "Read"])
    try hook(folder, "Stop", at: 23.35, ["prompt_id": "p-tn", "last_assistant_message": "done"])
    try folder.append("transcript.jsonl", try completionRecord())
    let step = signals.draining(now: Clock.at(24))
    signals = step.signals
    XCTAssertEqual(automaticStarts(step.events), [.automaticPromptRecorded(promptID: "p-tn")])
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(24)), .settled)
  }

  /// ⟲ review-cl1b LOW-a: a completion record with no `timestamp` can't be placed — read after its turn's
  /// `Stop`, its time would be the drain's and reopen that turn — so it stands in for nothing: the pane
  /// stays at its prompt, the look settled.
  func testACompletionRecordWithoutATimeStandsInForNothing() throws {
    let folder = try folder()
    var signals = try startedBackgroundTask(folder)
    try hook(folder, "PreToolUse", at: 22.56, ["tool_name": "Read"])
    try hook(folder, "Stop", at: 23.35, ["prompt_id": "p-tn", "last_assistant_message": "done"])
    let record = try completionRecord().replacingOccurrences(
      of: #","timestamp":"[^"]*""#, with: "", options: .regularExpression)
    XCTAssertFalse(record.contains("timestamp"))
    try folder.append("transcript.jsonl", record)
    let step = signals.draining(now: Clock.at(24))
    signals = step.signals
    XCTAssertEqual(automaticStarts(step.events), [])
    guard case .atPrompt = signals.machine.state else { return XCTFail("\(signals.machine.state)") }
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(24)), .settled)
  }

  /// ⟲ The record is read only after its turn failed, or after `/clear` restarted the session: neither is
  /// a clean turn end, and still the turn is over — the pane keeps holding as it did, the look is settled.
  func testALateTranscriptRecordNeverReopensAFailedOrRestartedPane() throws {
    let endings: [(String, [String: Any])] = [
      ("StopFailure", ["error": "server_error"]), ("SessionStart", ["source": "clear"]),
    ]
    for (event, fields) in endings {
      let folder = try folder()
      var signals = try startedBackgroundTask(folder)
      try hook(folder, "PreToolUse", at: 22.56, ["tool_name": "Read"])
      try hook(folder, event, at: 23.35, fields)
      let held = signals.draining(now: Clock.at(23.5)).signals.machine.state
      try folder.append("transcript.jsonl", try completionRecord())
      signals = signals.draining(now: Clock.at(24)).signals
      XCTAssertEqual(signals.machine.state, held, event)
      XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(24)), .settled, event)
    }
  }

  /// ⟲ The record is read only once the owner's next turn runs: that turn stays the owner's own — never
  /// one Claude started — and the completion turn's own end is not waited for again.
  func testALateTranscriptRecordNeverTakesTheOwnersNextTurn() throws {
    let folder = try folder()
    var signals = try startedBackgroundTask(folder)
    try hook(folder, "PreToolUse", at: 22.56, ["tool_name": "Read"])
    try hook(folder, "Stop", at: 23.35, ["prompt_id": "p-tn", "last_assistant_message": "done"])
    try hook(folder, "UserPromptSubmit", at: 30, ["prompt_id": "p2", "prompt": "thanks, what next?"])
    try folder.append("transcript.jsonl", try completionRecord())
    signals = signals.draining(now: Clock.at(31)).signals
    XCTAssertEqual(signals.machine.state, .working)
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(31)), .turnRunning)
  }

  /// ⟲ Both arrive — the usual case: the turn start counts once, from the hook line.
  func testBothSourcesCountTheCompletionTurnOnce() throws {
    let folder = try folder()
    let signals = try startedBackgroundTask(folder)
    try hook(folder, "UserPromptSubmit", at: 21.07, ["prompt_id": "p-tn", "prompt": Self.notification])
    try folder.append("transcript.jsonl", try completionRecord())
    let step = signals.draining(now: Clock.at(21.5))
    XCTAssertEqual(automaticStarts(step.events), [.automaticPrompt(promptID: "p-tn")])
    XCTAssertEqual(promptIDs(step.events), [])
    XCTAssertEqual(step.signals.machine.turnSettle(now: Clock.at(21.6)), .backgroundTaskTurnRunning)
  }

  /// ⟲ The record is read first (a drain of the transcript alone), then the hook line: once still.
  func testATranscriptRecordReadFirstCountsOnce() throws {
    let folder = try folder()
    var signals = try startedBackgroundTask(folder)
    try hook(folder, "UserPromptSubmit", at: 21.07, ["prompt_id": "p-tn", "prompt": Self.notification])
    try folder.append("transcript.jsonl", try completionRecord())
    let first = signals.drainingCLIFile(now: Clock.at(21.5))
    signals = first.signals
    let second = signals.drainingSpool(now: Clock.at(21.6))
    XCTAssertEqual(automaticStarts(first.events + second.events), [.automaticPromptRecorded(promptID: "p-tn")])
    XCTAssertEqual(second.signals.machine.turnSettle(now: Clock.at(21.7)), .backgroundTaskTurnRunning)
  }

  /// A record with no prompt id can't be matched to a hook line: it is left out (as before), never
  /// counted twice.
  func testARecordWithoutAPromptIDIsLeftOut() throws {
    let folder = try folder()
    let signals = try startedBackgroundTask(folder)
    let record = try Self.userRecord(Self.notification, promptID: "", at: 21.07, source: "system", origin: "task-notification")
      .replacingOccurrences(of: #""promptId":"","#, with: "")
    try folder.append("transcript.jsonl", record)
    let step = signals.draining(now: Clock.at(21.5))
    XCTAssertEqual(automaticStarts(step.events), [])
  }

  // MARK: A prompt the hook read as a notification (LOW-1)

  /// The owner pastes a whole notification as the prompt and presses Enter: the hook reads Claude's shape.
  private func ownerPastedNotification(_ folder: TempFolder, recordSource: String?, recordOrigin: String?) throws
    -> AgentPaneSignals
  {
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"])
    try hook(folder, "Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "hello"])
    var signals = pane(folder).draining(now: Clock.at(4)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(10))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(10.5))
    try hook(folder, "UserPromptSubmit", at: 10.6, ["prompt_id": "p1", "prompt": Self.notification])
    try folder.append(
      "transcript.jsonl", try Self.userRecord(Self.notification, promptID: "p1", at: 10.6, source: recordSource, origin: recordOrigin))
    return signals
  }

  /// ⟲ Its transcript record says a person typed it: it is the owner's prompt after all — proven his, it
  /// took his Enter (nothing holds as unseen after its turn), and its turn is not one Claude started.
  func testARecordTypedByAPersonMakesItTheOwnersPrompt() throws {
    let folder = try folder()
    let signals = try ownerPastedNotification(folder, recordSource: "typed", recordOrigin: "human")
    let step = signals.draining(now: Clock.at(11))
    let proven = step.events.compactMap { event -> String? in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
    XCTAssertEqual(proven, ["p1"])
    XCTAssertEqual(step.signals.machine.turnSettle(now: Clock.at(11)), .turnRunning)
    XCTAssertEqual(step.signals.machine.lastPromptSubmittedAt?.timeIntervalSince(Clock.at(10.6)) ?? 1, 0, accuracy: 0.001)
    try hook(folder, "Stop", at: 15, ["prompt_id": "p1", "last_assistant_message": "a notification"])
    let ended = step.signals.draining(now: Clock.at(16)).signals
    XCTAssertNil(ended.machine.unsentInput(now: Clock.at(30)))
  }

  /// ⟲ review-cl1b LOW-d: the correction runs once per prompt. The owner pressed Enter twice before the
  /// prompt went in (the first sent it; the second sent nothing anyone saw). A second record of the same
  /// prompt id — the record read again — never takes that second Enter: it still holds as unseen.
  func testTheCorrectionRunsOncePerPrompt() throws {
    let folder = try folder()
    try hook(folder, "SessionStart", at: 1, ["source": "startup"])
    try hook(folder, "UserPromptSubmit", at: 2, ["prompt_id": "p0", "prompt": "hi"])
    try hook(folder, "Stop", at: 3, ["prompt_id": "p0", "last_assistant_message": "hello"])
    var signals = pane(folder).draining(now: Clock.at(4)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(10))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(10.3))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(10.5))
    try hook(folder, "UserPromptSubmit", at: 10.6, ["prompt_id": "p1", "prompt": Self.notification])
    let record = try Self.userRecord(Self.notification, promptID: "p1", at: 10.6, source: "typed", origin: "human")
    try folder.append("transcript.jsonl", record)
    signals = signals.draining(now: Clock.at(11)).signals
    try folder.append("transcript.jsonl", record)
    signals = signals.draining(now: Clock.at(11.5)).signals
    try hook(folder, "Stop", at: 15, ["prompt_id": "p1", "last_assistant_message": "a notification"])
    signals = signals.draining(now: Clock.at(16)).signals
    XCTAssertEqual(signals.machine.unsentInput(now: Clock.at(30)), .unseenEnter, "the second Enter sent nothing seen")
  }

  /// ⟲ Its record says Claude made it, or says nothing: it stays Claude's (fail closed — the Enter holds as
  /// unseen until the next prompt).
  func testARecordThatIsNotAPersonsKeepsTheHooksReading() throws {
    for (source, origin) in [("system", "task-notification"), (nil, nil), (nil, "human")] as [(String?, String?)] {
      let folder = try folder()
      let signals = try ownerPastedNotification(folder, recordSource: source, recordOrigin: origin)
      let step = signals.draining(now: Clock.at(11))
      XCTAssertEqual(step.signals.machine.turnSettle(now: Clock.at(11)), .backgroundTaskTurnRunning, "\(String(describing: origin))")
      try hook(folder, "Stop", at: 15, ["prompt_id": "p1", "last_assistant_message": "a notification"])
      let ended = step.signals.draining(now: Clock.at(16)).signals
      XCTAssertEqual(ended.machine.unsentInput(now: Clock.at(30)), .unseenEnter, "\(String(describing: origin))")
    }
  }
}
