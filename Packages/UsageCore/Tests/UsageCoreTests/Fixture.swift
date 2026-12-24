import Foundation
import XCTest

/// Loads fixtures from the test bundle. `claude/` and `codex/` are S0's redacted live captures
/// (docs/evidence/usage-contract/fixtures, copied verbatim); `synthetic/` holds hand-made shapes
/// for cases S0 could not capture.
enum Fixture {
  static func data(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    let root = try XCTUnwrap(Bundle.module.resourceURL, file: file, line: line)
    let url = root.appendingPathComponent("Fixtures").appendingPathComponent(path)
    return try Data(contentsOf: url)
  }

  /// A pretty-printed S0 capture as the one stdout line the CLI actually writes.
  static func streamLine(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    let object = try JSONSerialization.jsonObject(with: try data(path, file: file, line: line))
    return try JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)
  }
}
