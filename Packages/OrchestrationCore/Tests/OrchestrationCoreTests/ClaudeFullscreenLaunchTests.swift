import CommandOSShell
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Chase 2026-10-14, "Always fullscreen": every Claude agent pane opens in Claude's fullscreen view
/// (`CLAUDE_CODE_NO_FLICKER=1`). Claude 2.1.300 otherwise picks its renderer per account, and the
/// classic one has no alternate screen for the paste check to read (v1k K7). Codex, shell and sign-in
/// panes never get it.
final class ClaudeFullscreenLaunchTests: XCTestCase {
  private let variable = "CLAUDE_CODE_NO_FLICKER"
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal", .work: "/private/tmp/fixtures/claude-work"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal", .work: "/private/tmp/fixtures/codex-home-work"])

  /// The environment the child process gets, through the real launcher, over an owner login environment.
  private func childEnvironment(_ request: SessionLaunchRequest, login: [String: String]) throws -> [String: String] {
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: login.merging(["PATH": "/usr/bin"]) { mine, _ in mine }),
      pathResolver: { name, _ in "/private/tmp/fixtures/\(name)" },
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    return try launcher.makeConfiguration(for: request).environment
  }

  /// New (shared folder and Own copy), resume, and a rotation successor all call `resolve` with these shapes.
  func testEveryClaudeLaunchShapeGetsFullscreen() throws {
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let conversations: [AgentConversationLaunch?] = [nil, .new(sessionID: UUID()), .resume(sessionID: "abc")]
    for subscription in [Subscription.claudePersonal, .claudeWork] {
      for conversation in conversations {
        for ownCopy in [false, true] {
          let request = try resolver.resolve(
            subscription: subscription, model: "opus", projectDirectory: "/private/tmp/repo", conversation: conversation,
            setsWorkingDirectory: ownCopy, banners: .untouched, automation: nil)
          let environment = try childEnvironment(request, login: [:])
          XCTAssertEqual(environment[variable], "1", "\(subscription) \(String(describing: conversation)) own=\(ownCopy)")
        }
      }
    }
  }

  /// With automation (agent identity, kickoff): the successor path. The key sits beside the others.
  func testAnAutomationLaunchKeepsItsOtherVariablesAndGetsFullscreen() throws {
    let automation = AutomationLaunchArgumentsTests.automation()
    let request = try AutomationLaunchArgumentsTests.request(.claudePersonal, automation)
    XCTAssertEqual(request.protectedEnvironmentOverrides[variable], "1")
    XCTAssertEqual(request.protectedEnvironmentOverrides["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"], "1")
    XCTAssertNotNil(request.protectedEnvironmentOverrides["COMMANDOS_AGENT_ID"])
  }

  /// Fullscreen always: the owner's own value in his login environment, off or on, becomes "1" for a
  /// Claude agent pane, even though every inherited `CLAUDE_CODE_*` is otherwise dropped.
  func testTheOwnersOwnValueIsOverriddenForAClaudeAgent() throws {
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let request = try resolver.resolve(
      subscription: .claudePersonal, model: "opus", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    for owners in ["0", "1", "", "false"] {
      let environment = try childEnvironment(request, login: [variable: owners, "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "1"])
      XCTAssertEqual(environment[variable], "1", "owner value '\(owners)'")
      XCTAssertNil(environment["CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN"], "owner value '\(owners)' kept the opt-out")
    }
  }

  /// A settings-file `env` block beats the process environment, so CommandOS's own `--settings` carries
  /// the pin too: both builders (no automation, and with automation).
  func testBothSettingsBuildersCarryTheFullscreenEnvBlock() throws {
    let expected = ["CLAUDE_CODE_NO_FLICKER": "1", "CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "0"]
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let plain = try resolver.resolve(
      subscription: .claudePersonal, model: "opus", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    let plainSettings = try AutomationLaunchArgumentsTests.settings(plain.arguments)
    XCTAssertEqual(plainSettings["env"] as? [String: String], expected)
    XCTAssertEqual(plainSettings["theme"] as? String, "auto")
    let withAutomation = try AutomationLaunchArgumentsTests.request(.claudePersonal, AutomationLaunchArgumentsTests.automation())
    let automationSettings = try AutomationLaunchArgumentsTests.settings(withAutomation.arguments)
    XCTAssertEqual(automationSettings["env"] as? [String: String], expected)
    XCTAssertEqual(automationSettings["theme"] as? String, "auto")
  }

  /// Codex gets no `--settings`, so no env block.
  func testACodexLaunchCarriesNoSettingsEnv() throws {
    let request = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexPersonal, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    XCTAssertFalse(request.arguments.contains("--settings"))
  }

  func testACodexLaunchDoesNotGetIt() throws {
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let request = try resolver.resolve(
      subscription: .codexPersonal, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    XCTAssertNil(request.protectedEnvironmentOverrides[variable])
    XCTAssertNil(request.environmentOverrides[variable])
    XCTAssertNil(try childEnvironment(request, login: [:])[variable])
  }

  func testAShellPaneDoesNotGetIt() throws {
    let request = SessionLaunchRequest.shell(commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: [:])
    XCTAssertNil(request.protectedEnvironmentOverrides[variable])
    XCTAssertNil(request.environmentOverrides[variable])
    XCTAssertNil(try childEnvironment(request, login: [:])[variable])
  }

  func testASignInPaneDoesNotGetIt() throws {
    let resolver = AgentSignInResolver(toolchain: toolchain)
    let request = try resolver.request(subscription: .claudePersonal, projectDirectory: "/private/tmp/repo")
    XCTAssertNil(request.protectedEnvironmentOverrides[variable])
    XCTAssertNil(request.environmentOverrides[variable])
  }
}
