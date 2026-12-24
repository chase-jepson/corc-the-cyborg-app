import Foundation
import XCTest

/// The C0b3 live Codex fixture (codex-cli 0.161.0, 2026-10-08; docs/evidence/codex-0161-probe2/
/// rollout-turns.jsonl, copied verbatim): every record of sessions G (the owner's `/goal`), GR (`codex
/// resume` of G with its goal active: a goal turn with no input) and AR's new part, reduced — `t` is
/// seconds from the session's launch, `type` the record's (or, for a turn event, the event's own) type,
/// `ptype` the payload type. `records(session:)` rebuilds rollout lines as Codex writes them, stamped
/// from the session's launch: G at 05:30:00.000Z (its `/goal` item at 05:30:08.589Z, as
/// `UnseenEnterTests` has it); GR and AR within the second their `task_started.started_at` says.
enum C0b3Fixture {
  static let path = "codex/c0b3-rollout-turns.jsonl"
  private static let launches: [String: Date] = [
    "G": Date(timeIntervalSince1970: 1_791_523_800), "GR": Date(timeIntervalSince1970: 1_791_523_835.5),
    "AR": Date(timeIntervalSince1970: 1_791_523_908.5),
  ]
  /// The event types the reduced file names as a record type.
  private static let events: Set<String> = ["task_started", "task_complete", "thread_goal_updated"]
  /// The fields the reduction added or renamed; never part of a payload.
  private static let reductionFields: Set<String> = ["session", "label", "t", "type", "ptype", "text", "meta_turn_id",
    "content_item_kinds", "chars", "encrypted_chars", "note"]

  /// When `session` launched.
  static func launch(of session: String) -> Date { launches[session] ?? .distantPast }

  /// The rows of `session` in file order, as rollout lines: all of them, or those at `rows` (indexes
  /// within the session).
  static func records(
    session: String, rows: Range<Int>? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [Data] {
    let found: [[String: Any]] = try Fixture.lines(path, file: file, line: line).compactMap { raw in
      let fields = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
      return fields?["session"] as? String == session ? fields : nil
    }
    if found.isEmpty { XCTFail("no C0b3 records for \(session)", file: file, line: line) }
    let picked = rows.map { Array(found[$0]) } ?? found
    return try picked.map { try rolloutLine($0, launch: launch(of: session)) }
  }

  /// How many of `session`'s rows Codex wrote within `seconds` of its launch.
  static func count(session: String, within seconds: TimeInterval) throws -> Int {
    try Fixture.lines(path).filter { raw in
      let fields = try JSONSerialization.jsonObject(with: raw) as? [String: Any]
      return fields?["session"] as? String == session && (fields?["t"] as? Double ?? .infinity) <= seconds
    }.count
  }

  /// One reduced row as the rollout line Codex wrote: `timestamp` first, then `type` and `payload`.
  private static func rolloutLine(_ row: [String: Any], launch: Date) throws -> Data {
    let type = try XCTUnwrap(row["type"] as? String)
    let seconds = try XCTUnwrap(row["t"] as? Double)
    var payload = row.filter { !reductionFields.contains($0.key) }
    let outer: String
    if events.contains(type) {
      outer = "event_msg"
      payload["type"] = type
    } else if type == "event_msg" || type == "response_item" {
      outer = type
      payload["type"] = row["ptype"]
    } else {
      outer = type
    }
    if outer == "event_msg", payload["type"] as? String == "token_count" {
      payload = ["type": "token_count", "info": [
        "total_token_usage": payload["total_token_usage"] ?? NSNull(),
        "model_context_window": payload["model_context_window"] ?? NSNull(),
      ]]
    }
    if outer == "response_item", payload["type"] as? String == "message" {
      payload["content"] = [["type": row["role"] as? String == "assistant" ? "output_text" : "input_text",
        "text": row["text"] as? String ?? ""]]
      var passthrough: [String: Any] = [:]
      if let kinds = row["content_item_kinds"] { passthrough["content_item_kinds"] = kinds }
      if let turn = row["meta_turn_id"] { passthrough["turn_id"] = turn }
      payload["internal_chat_message_metadata_passthrough"] = passthrough
    }
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(launch.addingTimeInterval(seconds))
    let body = try JSONSerialization.data(withJSONObject: ["type": outer, "payload": payload], options: [.sortedKeys])
    // Codex writes `timestamp` as the first key (codex-rs rollout/src/recorder.rs, 0.161.0).
    return Data(#"{"timestamp":"\#(stamp)","#.utf8) + body.dropFirst()
  }
}
