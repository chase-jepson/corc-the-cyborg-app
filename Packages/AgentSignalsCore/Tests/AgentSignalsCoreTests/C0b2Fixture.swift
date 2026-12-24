import Foundation
import XCTest

/// The C0b2 live Codex fixture (codex-cli 0.161.0, 2026-10-08; docs/evidence/codex-0161-reprobe/
/// rollout-turns.jsonl, copied verbatim: fake ids, long texts cut to their head and tail). Each record
/// names its `session` (`A` or `G`) and its `turn` (`launch`, `T1` … `T6`, `G1`, `G2`); the first line is
/// the file's own note.
enum C0b2Fixture {
  static let path = "codex/c0b2-rollout-turns.jsonl"

  /// The records of `session` in file order: all of them, or those of `turns` only.
  static func records(
    session: String, turns: Set<String>? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [Data] {
    let found = try Fixture.lines(path, file: file, line: line).filter { raw in
      let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
      guard fields?["session"] as? String == session, let turn = fields?["turn"] as? String else { return false }
      return turns?.contains(turn) ?? true
    }
    if found.isEmpty { XCTFail("no C0b2 records for \(session) \(turns ?? [])", file: file, line: line) }
    return found
  }

  /// `raw` with `change` applied to its fields: a variant of a live record.
  static func variant(_ raw: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
    var fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    change(&fields)
    return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
  }

  /// Whether `raw` is a `response_item` message with this role.
  static func isMessage(_ raw: Data, role: String) -> Bool {
    let fields = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
    let payload = fields?["payload"] as? [String: Any]
    return fields?["type"] as? String == "response_item" && payload?["type"] as? String == "message"
      && payload?["role"] as? String == role
  }
}
