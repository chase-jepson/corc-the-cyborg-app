import AgentSignalsCore
import Foundation
import XCTest
@testable import OrchestrationCore

/// CX8d, R4 of the first real Codex rotation: a Relaunch lost the effort a rotation carried. CX8e: it carries effort only, nothing about permissions. Rollout records in 0.164's shapes (`Cx8Fixture`), real files, the real argument builder.
final class CodexRelaunchCarryTests: XCTestCase {
  private var folder: URL!
  private let thread = "019a0000-0000-7000-8000-00000000c8d4"

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8d-relaunch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("2026/11/04"), withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func context(model: String = "gpt-6-luna", effort: String = "low", approval: String = "on-request", sandbox: String = "workspace-write", mode: String = "default") -> String {
    #"{"timestamp":"2026-11-04T20:15:13.000Z","type":"turn_context","payload":{"turn_id":"t","model":"\#(model)","effort":"\#(effort)","approval_policy":"\#(approval)","sandbox_policy":{"type":"\#(sandbox)","network_access":false,"exclude_tmpdir_env_var":false,"exclude_slash_tmp":false},"collaboration_mode":{"mode":"\#(mode)"}}}"#
  }

  private func writeRollout(_ lines: [String]) throws {
    let file = folder.appendingPathComponent("2026/11/04/rollout-2026-11-04T20-15-00-\(thread).jsonl")
    try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
  }

  private func effort(model: String = "gpt-6-luna") -> String? {
    CodexRelaunchCarry.effort(sessionsDirectory: folder, conversation: thread, model: model)
  }

  /// ⟲ The gap: the newest record's effort goes on the launch, the way a rotation passes it. No permission word, whatever the record says: `codex resume` restores those itself.
  func testARelaunchKeepsEffortAndSaysNothingAboutPermissions() throws {
    for (approval, sandbox) in [("on-request", "workspace-write"), ("never", "danger-full-access"), ("untrusted", "read-only")] {
      try writeRollout([context(approval: approval, sandbox: sandbox)])
      XCTAssertEqual(AgentLaunchResolver.codexEffortArguments(effort()), ["-c", #"model_reasoning_effort="low""#], "\(approval) \(sandbox)")
    }
  }

  /// ⟲ The newest record wins, and a user's words in between are no record.
  func testTheNewestRecordWins() throws {
    let userText = #"{"timestamp":"2026-11-04T20:15:14.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"turn_context effort high"}]}}"#
    try writeRollout([context(effort: "low"), userText, context(effort: "high")])
    XCTAssertEqual(effort(), "high")
  }

  /// ⟲ A Plan turn writes Plan's own effort: the session's stays.
  func testAPlanTurnsEffortIsNotTheSessions() throws {
    try writeRollout([context(effort: "low"), context(effort: "medium", mode: "plan")])
    XCTAssertEqual(effort(), "low")
  }

  /// ⟲ A word outside the allowlist goes nowhere.
  func testAWordOutsideTheAllowlistGoesNowhere() {
    XCTAssertEqual(AgentLaunchResolver.codexEffortArguments("high; rm -rf"), [])
  }

  /// ⟲ Effort only on the model its record ran.
  func testEffortStaysWithItsModel() throws {
    try writeRollout([context(model: "gpt-6-sol", effort: "high")])
    XCTAssertNil(effort(model: "gpt-6-luna"))
    XCTAssertEqual(effort(model: "gpt-6-sol"), "high")
  }

  /// ⟲ No rollout, or no record in it: the launch goes as it did.
  func testNoRecordCarriesNothing() throws {
    XCTAssertNil(effort())
    try writeRollout([#"{"timestamp":"2026-11-04T20:15:13.000Z","type":"session_meta","payload":{"id":"x"}}"#])
    XCTAssertNil(effort())
  }
}
