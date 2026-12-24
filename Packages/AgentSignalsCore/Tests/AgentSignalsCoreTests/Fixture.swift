import Foundation
import XCTest

/// Loads fixtures from the test bundle. `claude/` and `codex/` are C0's redacted copies
/// (docs/evidence/core3-contract-probe/ on probe/core3-c0b @ baab3b98, verbatim: fake ids,
/// /private/tmp paths); `codex/c0b-*` are C0b's live Codex copies (`C0bFixture`). Files named `*.synthetic.*` were built from the CLI binaries or from key
/// counts of local rollouts, not observed; the first real limit hit replaces them.
enum Fixture {
  static func data(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL, file: file, line: line)
    return try Data(contentsOf: root.appendingPathComponent("Fixtures").appendingPathComponent(path))
  }

  /// The non-empty lines of a JSONL fixture.
  static func lines(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> [Data] {
    try data(path, file: file, line: line).split(separator: UInt8(ascii: "\n")).map { Data($0) }.filter { !$0.isEmpty }
  }

  /// C0's captured stdin for one Claude hook event (`claude/hook-stdin.jsonl`), as the bytes Claude
  /// wrote. `run` picks a probe session when an event was captured in more than one.
  static func hookStdin(_ event: String, run: String? = nil, occurrence: Int = 0,
                        file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    let matches = try lines("claude/hook-stdin.jsonl", file: file, line: line).compactMap { raw -> Data? in
      guard let object = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
        object["_hook"] as? String == event, run == nil || object["_probe_run"] as? String == run,
        let stdin = object["stdin"]
      else { return nil }
      return try JSONSerialization.data(withJSONObject: stdin)
    }
    guard matches.indices.contains(occurrence) else {
      XCTFail("no captured \(event) stdin #\(occurrence)", file: file, line: line)
      throw FixtureError.missing(event)
    }
    return matches[occurrence]
  }

  enum FixtureError: Error {
    case missing(String)
  }
}
