import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionPaneCore
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Chase's Q119 (2026-10-12): a rotation's fresh session keeps the model and the permission mode the session has
/// NOW — a `/model` change, plan mode, auto mode. Before, it started on the model the session was launched with, in
/// the owner's default mode. Read from the session's own lines (the status line's `model.id`, the hooks'
/// `permission_mode`), through the helper's projection and `AgentPaneSignals`; if they say nothing, the fresh
/// session starts as before.
final class RotationCarriedSessionTests: XCTestCase {
  private static let agentName = "agent-carried-session"
  private static let base = Date(timeIntervalSince1970: 1_800_000_000)
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-q119-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  private func hook(_ fields: [String: Any], at seconds: TimeInterval) throws -> Data {
    var stdin = fields
    stdin["session_id"] = "00000000-0000-4000-8000-000000001190"
    stdin["transcript_path"] = folder.appendingPathComponent("no-such-transcript.jsonl").path
    return ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: fields["hook_event_name"] as? String ?? "",
      agent: Self.agentName, generation: 1, at: Self.base.addingTimeInterval(seconds))
  }

  private func statusLine(model: String?, at seconds: TimeInterval) throws -> Data {
    var stdin: [String: Any] = [
      "session_id": "00000000-0000-4000-8000-000000001190", "version": "2.1.300",
      "context_window": ["context_window_size": 200_000, "used_percentage": 10],
    ]
    stdin["model"] = ["id": model as Any, "display_name": "Model"]
    return StatusLineProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), agent: Self.agentName, generation: 1,
      at: Self.base.addingTimeInterval(seconds))
  }

  /// The pane's signals after `lines`, drained.
  private func session(_ lines: [Data]) throws -> ClaudeSessionSettings {
    let spool = folder.appendingPathComponent("signals.jsonl")
    try lines.reduce(Data(), +).write(to: spool)
    let signals = AgentPaneSignals(
      AgentPaneSignals.Configuration(
        agent: Self.agentName, generation: 1, subscription: .claudePersonal, spoolPath: spool.path,
        launchedAt: Self.base.addingTimeInterval(-1), launchVersion: "2.1.300", expectsStatusLine: true))
    return signals.draining(now: Self.base.addingTimeInterval(60)).signals.session
  }

  private func carried(_ session: ClaudeSessionSettings, provider: Provider = .claude) -> CarriedSession {
    RotationObservationMaker.carried(
      RotationPaneReading(
        agent: AgentRef(agentID: AgentID(), generation: .first), provider: provider, state: .starting, holds: [],
        reading: ContextReading(
          provider: provider, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
          observedAt: nil, source: .none, reason: "No reading yet."),
        lastCleanTurnEndAt: nil, isTurnOpen: false, dependents: .none, session: session))
  }

  // MARK: The session's own lines

  /// ⟲ A `/model` change shows as a status line naming another model than the session's first: that one is
  /// carried. The permission mode is the newest a main-chain hook named — plan mode after a turn in auto mode.
  func testAModelChangeAndThePermissionModeNowAreCarried() throws {
    let now = try session([
      try statusLine(model: "claude-opus-5-5", at: 0),
      try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "go", "permission_mode": "auto"], at: 1),
      try hook(["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "ok", "permission_mode": "auto"], at: 2),
      try statusLine(model: "claude-sonnet-5-5", at: 3),
      try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "plan it", "permission_mode": "plan"], at: 4),
    ])
    XCTAssertEqual(now.firstModelID, "claude-opus-5-5")
    XCTAssertEqual(now.modelID, "claude-sonnet-5-5")
    XCTAssertEqual(carried(now), CarriedSession(model: "claude-sonnet-5-5", permissionMode: "plan"))
  }

  /// ⟲ No `/model` change: no model is carried — the fresh session starts on the session's own launch model, as
  /// before (`opus` stays `opus`, not the id it resolved to). A status line with no model id changes nothing.
  func testTheSameModelIsNotCarried() throws {
    let now = try session([
      try statusLine(model: "claude-opus-5-5", at: 0),
      try statusLine(model: nil, at: 1),
      try statusLine(model: "claude-opus-5-5", at: 2),
    ])
    XCTAssertNil(now.changedModelID)
    XCTAssertEqual(carried(now), CarriedSession(model: nil, permissionMode: nil))
  }

  /// ⟲ A sub-agent's or a teammate's hook line names its own permission mode: never the session's.
  func testASubAgentsPermissionModeIsNotTheSessions() throws {
    let now = try session([
      try hook(["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Bash", "permission_mode": "default"], at: 1),
      try hook(
        ["hook_event_name": "PreToolUse", "prompt_id": "p1", "tool_name": "Bash", "permission_mode": "bypassPermissions",
         "agent_id": "fake-sub-agent-0001"], at: 2),
    ])
    XCTAssertEqual(now.permissionMode, "default")
  }

  /// ⟲ The session never said: nothing is carried. A Codex session carries nothing yet.
  func testNothingSaidNothingCarriedAndCodexCarriesNothing() {
    XCTAssertEqual(carried(ClaudeSessionSettings()), .none)
    let changed = ClaudeSessionSettings(firstModelID: "a", modelID: "b", permissionMode: "plan")
    XCTAssertEqual(carried(changed, provider: .codex), .none)
  }

  // MARK: The launch

  private let resolver = AgentLaunchResolver(
    toolchain: AgentToolchain(
      claudeExecutablePath: "/private/tmp/fixtures/claude",
      claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
      codexExecutablePath: "/private/tmp/fixtures/codex",
      codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"]))

  private func arguments(_ subscription: Subscription, mode: String?) throws -> [String] {
    try resolver.resolve(
      subscription: subscription, model: "opus", projectDirectory: "/private/tmp/project",
      banners: .untouched, automation: nil, permissionMode: mode
    ).arguments
  }

  /// ⟲ A Claude launch passes a carried mode right after its model — bypassPermissions too (Chase, 2026-10-15: the
  /// rotation passes it only to the same account); a word the CLI does not take, or none, passes nothing; a Codex
  /// launch never gets a Claude mode.
  func testTheLaunchPassesOnlyAModeClaudeTakes() throws {
    for mode in ["default", "manual", "acceptEdits", "plan", "auto", "dontAsk", "bypassPermissions"] {
      let claude = try arguments(.claudePersonal, mode: mode)
      let model = try XCTUnwrap(claude.firstIndex(of: "--model"))
      XCTAssertEqual(Array(claude[(model + 2)...].prefix(2)), ["--permission-mode", mode], mode)
    }
    for mode: String? in ["BypassPermissions", "Plan", "bogus", "", nil] {
      XCTAssertFalse(try arguments(.claudePersonal, mode: mode).contains("--permission-mode"), String(describing: mode))
    }
    XCTAssertFalse(try arguments(.codexPersonal, mode: "plan").contains("--permission-mode"))
    XCTAssertFalse(try arguments(.codexPersonal, mode: "plan").contains("plan"))
  }
}
