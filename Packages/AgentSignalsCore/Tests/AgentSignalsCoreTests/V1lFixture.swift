import Foundation
import XCTest
@testable import AgentSignalsCore

/// V1l's fixtures (Claude Code 2.1.296, `docs/evidence/v1l-claude-owed-rows-2026-10-09.md`; redacted and reviewed,
/// copied verbatim to `Fixtures/claude/v1l-*-2.1.296.jsonl`): the hook stdins, the hook timeline and the transcript
/// records of the live run (L1) and the zero-spend ones (z1: `/goal` typed at idle; z2: `/goal` typed while busy, then
/// a bash-mode `!sleep 4`). The evidence keeps a user record's text as `content`, where Claude writes
/// `message.content`, leaves the reply texts out, and tags each row with its run.
enum V1lFixture {
  /// The live run's kickoff turn's prompt id: its two `Stop`s carry it.
  static let kickoffID = "00000000-0000-4000-8000-000000000002"
  /// The hook stamps of each run, as seconds from its spawn (the timeline's `t`), placed on the transcript's
  /// clock: the live notification's user record (stamped 93.185 s, 02:03:00.105Z); z1's and z2's prompt records.
  static let liveSpawn = SignalTime.isoDate("2026-10-10T02:01:26.920Z")!
  static let z1Spawn = SignalTime.isoDate("2026-10-10T01:53:12.940Z")!
  static let z2Spawn = SignalTime.isoDate("2026-10-10T01:53:55.582Z")!

  static func live(_ t: TimeInterval) -> Date { liveSpawn.addingTimeInterval(t) }

  /// The V1l transcript records of `run`, as Claude writes them. An assistant record gets the reply its run's
  /// `Stop` carried (the evidence leaves the text out).
  static func records(run: String) throws -> [[String: Any]] {
    try Fixture.lines("claude/v1l-transcript-records-2.1.296.jsonl").compactMap { line in
      guard var record = try JSONSerialization.jsonObject(with: line) as? [String: Any], record["run"] as? String == run
      else { return nil }
      let note = record["note"] as? String ?? ""
      for key in ["code_reading", "note", "run"] { record[key] = nil }
      switch record["type"] as? String {
      case "user":
        if let content = record.removeValue(forKey: "content") { record["message"] = ["role": "user", "content": content] }
      case "assistant":
        let reply = note.hasPrefix("turn 1") ? "k1-ok" : note.hasPrefix("the continued") ? "goal-ok" : "noted"
        record["message"] = [
          "role": "assistant", "id": "msg-\(record["timestamp"] as? String ?? "")", "stop_reason": record["stop_reason"] ?? "",
          "content": [["type": "text", "text": reply]],
        ]
        record["blocks"] = nil
        record["stop_reason"] = nil
      default:
        break
      }
      return record
    }
  }

  static func line(_ record: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self) + "\n"
  }

  static func parse(_ record: [String: Any]) throws -> ClaudeTranscriptRecord {
    ClaudeTranscriptParser.parse(line: Data(try line(record).utf8))
  }

  /// The record of `run` whose note starts with `note`.
  static func record(run: String, note: String) throws -> [String: Any] {
    let rows = try Fixture.lines("claude/v1l-transcript-records-2.1.296.jsonl").compactMap {
      try JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    let index = try XCTUnwrap(rows.filter { $0["run"] as? String == run }.firstIndex { ($0["note"] as? String ?? "").hasPrefix(note) })
    return try records(run: run)[index]
  }

  /// One captured hook stdin of `run`, by event and time.
  static func stdin(run: String, event: String, at t: Double) throws -> [String: Any] {
    let rows = try Fixture.lines("claude/v1l-hook-stdin-2.1.296.jsonl").compactMap {
      try JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    let row = rows.first { $0["run"] as? String == run && $0["event"] as? String == event && $0["t"] as? Double == t }
    return try XCTUnwrap(row?["stdin"] as? [String: Any], "\(run) \(event) \(t)")
  }
}

/// A pane fed V1l's shapes: its folders, its hook lines and its transcript.
class V1lPaneTestCase: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("transcript.jsonl", "")
    return folder
  }

  func pane(_ folder: TempFolder, launchedAt: Date) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: launchedAt, launchVersion: "2.1.296", expectsStatusLine: false))
  }

  /// A hook line from `stdin` (a captured one, or one built here), stamped `at`, naming the folder's transcript.
  func hook(_ folder: TempFolder, _ stdin: [String: Any], at: Date, transcript: String = "transcript.jsonl") throws {
    var stdin = stdin
    stdin["transcript_path"] = folder.path(transcript)
    let event = stdin["hook_event_name"] as? String ?? ""
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1, at: at)
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  func liveHook(_ folder: TempFolder, _ event: String, at t: Double, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "00000000-0000-4000-8000-000000000001"
    try hook(folder, stdin, at: V1lFixture.live(t))
  }

  func append(_ folder: TempFolder, _ records: [[String: Any]]) throws {
    try folder.append("transcript.jsonl", try records.map(V1lFixture.line).joined())
  }

  static func turnEnds(_ events: [PaneSignalEvent]) -> [TurnEnd] {
    events.compactMap { event in
      guard case .signal(let signal) = event, case .turnEnded(let end) = signal.kind else { return nil }
      return end
    }
  }

  static func isAtPrompt(_ state: AgentInputState) -> Bool {
    if case .atPrompt = state { return true }
    return false
  }

  /// A typed prompt's record, as Claude 2.1.296 writes one.
  static func typedRecord(_ promptID: String, _ text: String, at: Date) -> [String: Any] {
    [
      "type": "user", "promptId": promptID, "promptSource": "typed", "origin": ["kind": "human"], "turnOrigin": "human",
      "timestamp": transcriptStamp(at), "message": ["role": "user", "content": text],
    ]
  }
}
