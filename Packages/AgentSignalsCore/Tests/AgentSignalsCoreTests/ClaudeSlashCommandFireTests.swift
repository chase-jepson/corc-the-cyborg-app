import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-cl3c (review-cl3b SHOULD-3): a cron fire whose prompt is a slash command — `/loop 5m /some-skill`, a
/// durable task with a `/` prompt — on Claude Code 2.1.296. Live, zero spend (`Fixtures/claude/
/// cl3c-slash-fires-2.1.296.jsonl`): an isolated, logged-out config whose folder has a project command and a
/// project skill and two every-minute durable tasks, "/cl3c-probe from-cron" and "/cl3c-skill"; a typed
/// "/cl3c-probe typed" first. Each fire runs `UserPromptExpansion` and a `UserPromptSubmit` whose prompt is the
/// command as typed, then fails "Not logged in". Its user record is the command's own record —
/// `<command-message>…</command-message>\n<command-name>/…</command-name>[\n<command-args>…]` — with the UPS
/// `prompt_id`, `turnOrigin` "scheduled", `scheduledTaskId` and `scheduledFireId`, and no `isMeta`,
/// `promptSource` or `origin`; an `isMeta` `turnCompanion` record with the expanded text follows it. The typed
/// command's record has the same text shape with `origin.kind` and `turnOrigin` "human" (and no `promptSource`).
/// Each fire's record reached the file 40–46 ms after its hook started; the typed one 135 ms after (after
/// its `StopFailure`).
final class ClaudeSlashCommandFireTests: XCTestCase {
  private static let fixture = "claude/cl3c-slash-fires-2.1.296.jsonl"
  private static let typedID = "00000000-0000-4000-8000-000000005001"
  private static let commandFireID = "00000000-0000-4000-8000-000000005002"
  private static let skillFireID = "00000000-0000-4000-8000-000000005003"
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: The fixture

  private static func rows(_ kind: String) throws -> [[String: Any]] {
    try Fixture.lines(fixture).compactMap { line in
      guard let row = try JSONSerialization.jsonObject(with: line) as? [String: Any], row["row"] as? String == kind else {
        return nil
      }
      return row
    }
  }

  /// The probe's transcript records as Claude wrote them (the fixture's own keys dropped).
  private static func records() throws -> [[String: Any]] {
    try rows("transcript").map { row in row.filter { !["row", "run", "seen_t"].contains($0.key) } }
  }

  private static func userRecords(promptID: String) throws -> [[String: Any]] {
    try records().filter { $0["type"] as? String == "user" && $0["promptId"] as? String == promptID }
  }

  private static func line(_ record: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }

  private static func parse(_ record: [String: Any]) throws -> ClaudeTranscriptRecord {
    ClaudeTranscriptParser.parse(line: Data(try line(record).utf8))
  }

  /// When the hook `event` of prompt `id` started, in seconds from the spawn.
  private static func hookTime(_ event: String, promptID id: String) throws -> TimeInterval {
    try XCTUnwrap(rows("hook").first { $0["event"] as? String == event && $0["prompt_id"] as? String == id }?["t"] as? Double)
  }

  /// When the command record of prompt `id` first showed in the file, in seconds from the spawn.
  private static func recordSeen(promptID id: String) throws -> TimeInterval {
    try XCTUnwrap(
      rows("transcript").first { $0["type"] as? String == "user" && $0["promptId"] as? String == id }?["seen_t"] as? Double)
  }

  // MARK: The parser

  /// ⟲ Every user record of the probe, as the parser reads it: a fire's command record says Claude started its
  /// turn (`turnOrigin` "scheduled") — a prompt record whose signal says so, with its prompt id — where it used to
  /// be dropped as Claude's own before its `turnOrigin` was read. The typed command's record says a person started
  /// its turn: no prompt record (its `UserPromptSubmit` was the prompt), but it names the prompt. The companion and
  /// caveat records stay meta; `/exit`'s record (no `turnOrigin`) and its output stay Claude's own.
  func testTheParserReadsWhoStartedEachSlashCommand() throws {
    var fires: [String] = []
    for record in try Self.records() where record["type"] as? String == "user" {
      let parsed = try Self.parse(record)
      let id = record["promptId"] as? String
      let text = (record["message"] as? [String: Any])?["content"] as? String ?? ""
      let isCommand = text.hasPrefix("<command-message>")
      switch (record["turnOrigin"] as? String, isCommand, record["isMeta"] as? Bool ?? false) {
      case ("scheduled", true, false):
        fires += [id ?? "?"]
        guard case .userPrompt(let prompt) = parsed else { return XCTFail("\(record)") }
        XCTAssertEqual(prompt.promptID, id)
        XCTAssertTrue(prompt.isClaudeStarted)
        XCTAssertFalse(prompt.isPersonTyped)
        XCTAssertEqual(
          parsed.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0))?.kind,
          .automaticPromptRecorded(promptID: id))
      case ("human", true, false):
        XCTAssertEqual(parsed, .personCommand(promptID: Self.typedID))
        XCTAssertNil(parsed.signal(generation: 1, subscription: .claudePersonal, receivedAt: Clock.at(0)))
      case (nil, _, true):
        XCTAssertEqual(parsed, .other(type: "user/meta"), "\(record)")
      default:
        XCTAssertEqual(parsed, .other(type: "user/claude-own"), "\(record)")
      }
    }
    XCTAssertEqual(fires, [Self.commandFireID, Self.skillFireID])
  }

  /// ⟲ Only a slash command's own record turns on `turnOrigin` — and a local command's output record with a prompt
  /// id (V1l delta 3, `ClaudeStopHookTurnTests`): a shell command's records and an interrupt stay Claude's own
  /// whatever the record says, and so does a local command's output with no prompt id. A command record that names
  /// no one stays Claude's own too (`/exit`, `/cost`: no `UserPromptSubmit`).
  func testOnlyACommandRecordWithATurnOriginNamesItsPrompt() throws {
    var record = try XCTUnwrap(Self.userRecords(promptID: Self.commandFireID).first)
    for text in [
      "<bash-input>ls</bash-input>", "<bash-stdout></bash-stdout>", "[Request interrupted by user]",
      "<local-command-caveat>x</local-command-caveat>",
    ] {
      record["message"] = ["role": "user", "content": text]
      for turnOrigin in ["scheduled", "human"] {
        record["turnOrigin"] = turnOrigin
        XCTAssertEqual(try Self.parse(record), .other(type: "user/claude-own"), "\(turnOrigin) \(text)")
      }
    }
    var output = record
    output["message"] = ["role": "user", "content": "<local-command-stdout>ok</local-command-stdout>"]
    output["promptId"] = nil
    for turnOrigin in ["scheduled", "human"] {
      output["turnOrigin"] = turnOrigin
      XCTAssertEqual(try Self.parse(output), .other(type: "user/claude-own"), "\(turnOrigin), no prompt id")
    }
    record["message"] = ["role": "user", "content": "<command-name>/cost</command-name>\n<command-message>cost</command-message>"]
    record["turnOrigin"] = nil
    XCTAssertEqual(try Self.parse(record), .other(type: "user/claude-own"))
  }

  // MARK: A pane

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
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
  }

  /// The prompt `id`'s records, as Claude wrote them, restamped `seconds` after the test clock's origin.
  private func records(_ folder: TempFolder, promptID id: String, at seconds: TimeInterval) throws {
    let stamp = Clock.at(seconds).ISO8601Format(
      .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    for var record in try Self.userRecords(promptID: id) {
      record["timestamp"] = stamp
      try folder.append("transcript.jsonl", try Self.line(record))
    }
  }

  private func pane(_ folder: TempFolder) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: "2.1.296", expectsStatusLine: false))
  }

  private func ownerProven(_ events: [PaneSignalEvent]) -> [String?] {
    events.compactMap { event in
      guard case .prompt(let prompt) = event, prompt.isOwnerProven else { return nil }
      return prompt.promptID
    }
  }

  /// ⟲ SHOULD-3: the probe's fire of "/cl3c-probe from-cron" (UPS at 55.395 s, its record in the file 40 ms
  /// later, `StopFailure` at 55.461 s) comes 1.0 s after the owner typed `/co` and pressed Enter on a completion
  /// (nothing went in). The fire's record says Claude started the turn: the Enter goes back untaken, the fire is
  /// no prompt of the owner's, and its turn is Claude's own work while it runs — not settled. (It used to be
  /// dropped as Claude's own record: the hold lapsed, and the fire took the Enter.)
  func testASlashCommandFireNeverTakesTheOwnersEnter() throws {
    let folder = try folder()
    let fire = try Self.hookTime("UserPromptSubmit", promptID: Self.commandFireID)
    let seen = try Self.recordSeen(promptID: Self.commandFireID)
    try hook(folder, "SessionStart", at: 0.292, ["source": "startup"])
    var signals = pane(folder).draining(now: Clock.at(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(fire - 1.3))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(fire - 1.0))
    try hook(folder, "UserPromptSubmit", at: fire, ["prompt_id": Self.commandFireID, "prompt": "/cl3c-probe from-cron"])
    let line = signals.draining(now: Clock.at(fire + 0.02))
    signals = line.signals
    try records(folder, promptID: Self.commandFireID, at: fire + 0.08)
    let recorded = signals.draining(now: Clock.at(seen + 0.01))
    signals = recorded.signals
    XCTAssertEqual(ownerProven(line.events + recorded.events), [], "a fire is no prompt of the owner's")
    XCTAssertEqual(signals.machine.turnSettle(now: Clock.at(seen + 0.01)), .backgroundTaskTurnRunning)
    let lapsed = signals.draining(now: Clock.at(fire + 2))
    XCTAssertEqual(ownerProven(lapsed.events), [], "nothing is left to lapse into the owner's")
    XCTAssertEqual(lapsed.signals.machine.unsentInput(now: Clock.at(fire + 2.5)), .unseenEnter, "the Enter sent nothing seen")
  }

  /// ⟲ Item 1: the owner's own slash command — typed "/cl3c-probe typed", its Enter just before its
  /// `UserPromptExpansion` — holds its Enter until its record says who started the turn, like any typed-looking
  /// start. Its record is the command's own (`turnOrigin` "human"): the prompt takes its Enter there, proven the
  /// owner's, 135 ms after its hook — not at the 1 s lapse. In the probe the record came after the `StopFailure`.
  func testTheOwnersSlashCommandIsProvenAtItsRecord() throws {
    let folder = try folder()
    let expansion = try Self.hookTime("UserPromptExpansion", promptID: Self.typedID)
    let submit = try Self.hookTime("UserPromptSubmit", promptID: Self.typedID)
    let failed = try Self.hookTime("StopFailure", promptID: Self.typedID)
    let seen = try Self.recordSeen(promptID: Self.typedID)
    try hook(folder, "SessionStart", at: 0.292, ["source": "startup"])
    var signals = pane(folder).draining(now: Clock.at(1)).signals
    signals = signals.recordingUserInput(isSubmitKey: false, at: Clock.at(2.9))
    signals = signals.recordingUserInput(isSubmitKey: true, at: Clock.at(expansion - 0.03))
    try hook(folder, "UserPromptSubmit", at: submit, ["prompt_id": Self.typedID, "prompt": "/cl3c-probe typed"])
    try hook(folder, "StopFailure", at: failed, ["prompt_id": Self.typedID, "error": "authentication_failed"])
    let lines = signals.draining(now: Clock.at(failed + 0.01))
    signals = lines.signals
    XCTAssertEqual(ownerProven(lines.events), [], "the proof waits for the record")
    try records(folder, promptID: Self.typedID, at: submit - 0.02)
    let recorded = signals.draining(now: Clock.at(seen + 0.01))
    signals = recorded.signals
    XCTAssertEqual(ownerProven(recorded.events), [Self.typedID], "proven at its record, not at the lapse")
    XCTAssertNil(signals.machine.unsentInput(now: Clock.at(seen + 0.01)), "the Enter went with its prompt")
  }
}
