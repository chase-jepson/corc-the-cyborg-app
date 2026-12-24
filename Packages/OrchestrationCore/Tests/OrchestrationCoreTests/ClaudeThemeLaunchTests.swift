import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// Themes plan §9 (TH4a: Mechanism A): every Claude launch — new, resumed, or without a conversation —
/// runs Claude Code's "auto" theme, which reads the pane's background and re-reads it on a theme-switch
/// report. One JSON key only, so none of the user's other settings is overridden. Codex has no such
/// setting (it reads the terminal colors when it starts).
final class ClaudeThemeLaunchTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])

  private func arguments(_ subscription: Subscription, _ conversation: AgentConversationLaunch?) throws -> [String] {
    try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: subscription, model: "opus", projectDirectory: "/private/tmp/project",
      conversation: conversation, banners: .untouched, automation: nil
    ).arguments
  }

  func testEveryClaudeLaunchRunsTheAutoThemeOnce() throws {
    let conversations: [AgentConversationLaunch?] = [
      .new(sessionID: UUID()), .resume(sessionID: "abc-123"), nil,
    ]
    for conversation in conversations {
      let arguments = try arguments(.claudePersonal, conversation)
      XCTAssertEqual(arguments.filter { $0 == "--settings" }.count, 1, "\(String(describing: conversation))")
      let index = try XCTUnwrap(arguments.firstIndex(of: "--settings"))
      let json = try XCTUnwrap(arguments[index + 1].data(using: .utf8))
      let settings = try XCTUnwrap(try JSONSerialization.jsonObject(with: json) as? [String: Any])
      XCTAssertEqual(settings.keys.sorted(), ["env", "theme"], "two keys: the user's other settings stay theirs")
      XCTAssertEqual(settings["theme"] as? String, "auto")
      XCTAssertEqual(
        settings["env"] as? [String: String],
        ["CLAUDE_CODE_NO_FLICKER": "1", "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "0"])
    }
  }

  func testCodexGetsNoThemeFlag() throws {
    XCTAssertFalse(try arguments(.codexPersonal, nil).contains("--settings"))
    XCTAssertFalse(try arguments(.codexPersonal, .resume(sessionID: "abc")).contains("--settings"))
  }
}
