import Foundation
import PlaybookRunner
import XCTest

/// PB0's retained live evidence (`docs/evidence/playbooks/`, redacted): real CLI output, so these
/// tests check the runner against what Claude Code 2.1.286 actually printed.
enum PB0Evidence {
  static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // PlaybookRunnerTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // PlaybookCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()

  static func json(_ name: String) throws -> [String: Any] {
    let url = repositoryRoot.appendingPathComponent("docs/evidence/playbooks/claude/\(name)")
    let data = try Data(contentsOf: url)
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(name) is not an object")
  }

  /// The init event of the pinned argv under `--restricted` (run C1): tools Glob/Grep/Read, no MCP,
  /// two built-in plugins, dontAsk, API key source none, haiku, 2.1.286.
  static func pinnedInit() throws -> [String: Any] { try json("v1-init-pinned-restricted.json") }

  /// The working folder the pinned init reports (PB0's scratch copy).
  static func pinnedInitFolder() throws -> String {
    try XCTUnwrap(try pinnedInit()["cwd"] as? String)
  }

  /// The expectation PB0's pinned run (haiku, 2.1.x, its scratch copy) passes.
  static func pinnedExpectation(model: String = "haiku") throws -> ClaudeInitExpectation {
    ClaudeInitExpectation(
      model: model, tools: ["Read", "Grep", "Glob"], pinnedMinorVersions: [AuditCLIMinorVersion(major: 2, minor: 1)],
      workingDirectory: try pinnedInitFolder())
  }

  /// The control run without `--restricted` and with a dummy API key left in: 6 plugins (4
  /// installed), API key source `ANTHROPIC_API_KEY`.
  static func unrestrictedInit() throws -> [String: Any] { try json("v1-init-control-unrestricted-dummy-key.json") }

  static func line(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }
}
