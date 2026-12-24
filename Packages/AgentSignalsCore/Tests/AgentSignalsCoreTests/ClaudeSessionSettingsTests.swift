import Foundation
import XCTest
@testable import AgentSignalsCore

/// Chase's Q119 (2026-10-12): what a Claude session runs with now — its model (status line `model.id`) and its
/// permission mode (the hooks' `permission_mode`) — for a rotation's fresh session to keep.
final class ClaudeSessionSettingsTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 3, subscription: testAccount)

  /// ⟲ The first model a status line names stays the one the session started on; a later other one is a change.
  /// A line with no model changes nothing.
  func testTheFirstModelStaysAndAChangeShows() {
    let started = ClaudeSessionSettings().noting(modelID: "claude-opus-5-5")
    XCTAssertNil(started.changedModelID)
    XCTAssertNil(started.noting(modelID: nil).noting(modelID: "").changedModelID)
    let changed = started.noting(modelID: "claude-sonnet-5-5")
    XCTAssertEqual(changed.firstModelID, "claude-opus-5-5")
    XCTAssertEqual(changed.changedModelID, "claude-sonnet-5-5")
    XCTAssertNil(changed.noting(modelID: "claude-opus-5-5").changedModelID, "back to the first: no change")
  }

  /// ⟲ The newest mode a hook names wins; a hook that names none keeps it.
  func testTheNewestPermissionModeWins() {
    let session = ClaudeSessionSettings().noting(permissionMode: "auto").noting(permissionMode: "plan")
    XCTAssertEqual(session.permissionMode, "plan")
    XCTAssertEqual(session.noting(permissionMode: nil).noting(permissionMode: "").permissionMode, "plan")
  }

  /// ⟲ The helper's projection keeps `permission_mode` on the spool line, and the app reads it back; a hook with
  /// none (a `SessionStart`) has none.
  func testTheSpoolLineKeepsThePermissionMode() throws {
    func read(_ fields: [String: Any]) throws -> ClaudeHookEvent {
      var stdin = fields
      stdin["session_id"] = "s"
      stdin["transcript_path"] = "/private/tmp/t.jsonl"
      let line = ClaudeHookProjection.line(
        stdin: try JSONSerialization.data(withJSONObject: stdin), event: fields["hook_event_name"] as? String ?? "",
        agent: testAgent, generation: 3, at: Clock.at(1))
      guard case .hook(let hook) = reader.read(line: line) else { throw XCTSkip("not a hook line") }
      return hook
    }
    XCTAssertEqual(
      try read(["hook_event_name": "UserPromptSubmit", "prompt_id": "p", "prompt": "x", "permission_mode": "plan"])
        .permissionMode, "plan")
    XCTAssertEqual(
      try read(["hook_event_name": "Stop", "prompt_id": "p", "last_assistant_message": "ok", "permission_mode": "acceptEdits"])
        .permissionMode, "acceptEdits")
    XCTAssertNil(try read(["hook_event_name": "SessionStart", "source": "startup"]).permissionMode)
  }
}
