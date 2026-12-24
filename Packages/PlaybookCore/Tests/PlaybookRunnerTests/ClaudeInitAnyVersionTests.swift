import Foundation
import XCTest

@_spi(CorcAnswer) @testable import PlaybookRunner

/// Step 6 K1 item 2: Corc's Claude leg checks P0's zero-tool init with an any-version expectation
/// (Chase's any-version ruling, 2026-10-23). Additive: an audit's expectation still pins its minors.
final class ClaudeInitAnyVersionTests: XCTestCase {
  /// P0 row C9's init (2.1.310, the zero-tool form under `--restricted`).
  private func p0Init() throws -> [String: Any] {
    let url = CorcP0Evidence.url("claude/c-live-sysprompt-toolask-1.stdout.jsonl")
    let first = try XCTUnwrap(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").first)
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
  }

  private func expectation(_ folder: String) -> ClaudeInitExpectation {
    .anyVersion(model: "haiku", tools: [], workingDirectory: folder)
  }

  /// P0's init passes: no tools, a Haiku id for `haiku`, the work folder, no MCP, three built-ins,
  /// `dontAsk`, API key source `none`, version 2.1.310.
  func testP0sZeroToolInitPasses() throws {
    let event = try p0Init()
    XCTAssertEqual(ClaudeInitAttestation.check(event, against: expectation(try XCTUnwrap(event["cwd"] as? String))), [])
  }

  /// ⟲ Any readable version passes; an audit's pinned minors still refuse one outside them.
  func testAnyReadableVersionPassesOnlyTheAnyVersionExpectation() throws {
    var event = try p0Init()
    let folder = try XCTUnwrap(event["cwd"] as? String)
    event["claude_code_version"] = "3.0.0"
    XCTAssertEqual(ClaudeInitAttestation.check(event, against: expectation(folder)), [])
    let pinned = ClaudeInitExpectation(
      model: "haiku", tools: [], pinnedMinorVersions: [AuditCLIMinorVersion(major: 2, minor: 1)],
      workingDirectory: folder)
    XCTAssertEqual(ClaudeInitAttestation.check(event, against: pinned), [.version("3.0.0")])
    XCTAssertFalse(pinned.acceptsAnyVersion)
  }

  /// ⟲ A missing or unreadable version still fails closed.
  func testAMissingOrOddVersionStillFails() throws {
    var event = try p0Init()
    let folder = try XCTUnwrap(event["cwd"] as? String)
    event["claude_code_version"] = "2.1"
    XCTAssertEqual(ClaudeInitAttestation.check(event, against: expectation(folder)), [.version("2.1")])
    event.removeValue(forKey: "claude_code_version")
    XCTAssertEqual(
      ClaudeInitAttestation.check(event, against: expectation(folder)), [.version(ClaudeInitMismatch.missing)])
  }

  /// P0 C2: without `--tools ""` the init lists tools, and an empty allowed set refuses every one.
  /// An API key in play and another folder refuse too.
  func testToolsAKeyAndAnotherFolderStillFail() throws {
    var event = try p0Init()
    let folder = try XCTUnwrap(event["cwd"] as? String)
    event["tools"] = ["Read", "Task"]
    event["apiKeySource"] = "ANTHROPIC_API_KEY"
    XCTAssertEqual(
      ClaudeInitAttestation.check(event, against: expectation(folder + "-other")),
      [.tools(["Read", "Task"]), .apiKeySource("ANTHROPIC_API_KEY"), .workingDirectory(folder)])
  }
}
