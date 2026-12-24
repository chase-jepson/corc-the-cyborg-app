import Foundation
import XCTest

/// The C0b live Codex fixtures (codex-cli 0.157.1, 2026-10-08; docs/evidence/core3-contract-probe/codex/,
/// copied verbatim: fake ids, /private/tmp paths). `c0b-screens.txt` holds rendered screens under
/// `===== <title>` lines; `c0b-rollout-turns.jsonl` holds live rollout records, each labeled in `_c0b`
/// with its turn (`T1` … `T7`).
enum C0bFixture {
  /// The screen under the first title that starts with `title`.
  static func screen(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
    let text = String(decoding: try Fixture.data("codex/c0b-screens.txt", file: file, line: line), as: UTF8.self)
    guard let block = text.components(separatedBy: "\n===== ").dropFirst().first(where: { $0.hasPrefix(title) }) else {
      XCTFail("no C0b screen \(title)", file: file, line: line)
      throw Fixture.FixtureError.missing(title)
    }
    return block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().joined()
  }

  /// The rollout records of turn `turn` (`"T3"`), in file order.
  static func rollout(_ turn: String, file: StaticString = #filePath, line: UInt = #line) throws -> [Data] {
    let lines = try Fixture.lines("codex/c0b-rollout-turns.jsonl", file: file, line: line).filter { raw in
      let label = (try? JSONSerialization.jsonObject(with: raw) as? [String: Any])?["_c0b"] as? String
      return label.map { $0.hasPrefix("\(turn):") || $0.hasPrefix("\(turn) ") } ?? false
    }
    if lines.isEmpty { XCTFail("no C0b rollout records for \(turn)", file: file, line: line) }
    return lines
  }

  /// The session's first record (`session_meta`, `cli_version` 0.157.1).
  static func sessionMeta(file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    try XCTUnwrap(try Fixture.lines("codex/c0b-rollout-turns.jsonl", file: file, line: line).first, file: file, line: line)
  }
}
