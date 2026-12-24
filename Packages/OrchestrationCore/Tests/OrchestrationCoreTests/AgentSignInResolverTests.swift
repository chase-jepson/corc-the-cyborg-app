import XCTest
import SessionAllocation
import SessionPaneCore
@testable import OrchestrationCore

/// PP4: the ask's "Sign in" runs the provider's own sign-in command in a terminal, for the exact account
/// the agent would use. CommandOS only starts it: the CLI and the browser handle every credential.
final class AgentSignInResolverTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [
      .personal: "/private/tmp/fixtures/claude-personal",
      .work: "/private/tmp/fixtures/claude-work",
    ],
    claudeDefaultConfigDir: "/private/tmp/fixtures/claude-personal",
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-personal"])

  private func request(_ subscription: Subscription) throws -> SessionLaunchRequest {
    try AgentSignInResolver(toolchain: toolchain).request(
      subscription: subscription, projectDirectory: "/private/tmp/repo")
  }

  /// ⟲ The commands are pinned: `claude auth login` and `codex login`, run from the found binaries in
  /// the project folder. No key, token or `--with-api-key`: CommandOS never handles a credential.
  func testTheSignInCommandsArePinned() throws {
    let claude = try request(.claudePersonal)
    XCTAssertEqual(claude.configuredExecutablePath, "/private/tmp/fixtures/claude")
    XCTAssertEqual(claude.arguments, ["auth", "login"])
    XCTAssertEqual(claude.projectDirectory, "/private/tmp/repo")

    let codex = try request(.codexPersonal)
    XCTAssertEqual(codex.configuredExecutablePath, "/private/tmp/fixtures/codex")
    XCTAssertEqual(codex.arguments, ["login"])
  }

  /// ⟲ Claude's default folder signs in with no `CLAUDE_CONFIG_DIR` at all — not even an inherited one
  /// — exactly as its agents launch; any other folder sets it. Otherwise the sign-in lands in a
  /// different Keychain entry than the agent reads.
  func testClaudeSignsInToTheSameFolderItsAgentsUse() throws {
    let personal = try request(.claudePersonal)
    XCTAssertNil(personal.environmentOverrides["CLAUDE_CONFIG_DIR"])
    XCTAssertTrue(personal.removedEnvironmentPrefixes.contains("CLAUDE_CONFIG_DIR"))

    let work = try request(.claudeWork)
    XCTAssertEqual(work.environmentOverrides["CLAUDE_CONFIG_DIR"], "/private/tmp/fixtures/claude-work")
    XCTAssertFalse(work.removedEnvironmentPrefixes.contains("CLAUDE_CONFIG_DIR"))
  }

  /// ⟲ Codex signs in with the account's `CODEX_HOME`.
  func testCodexSignsInToTheAccountsHome() throws {
    XCTAssertEqual(try request(.codexPersonal).environmentOverrides["CODEX_HOME"], "/private/tmp/fixtures/codex-personal")
  }

  /// ⟲ The agent launch strip applies, and no billing key or other endpoint reaches the sign-in.
  func testTheSignInDropsHostMarkersAndBillingVariables() throws {
    for subscription in [Subscription.claudePersonal, .claudeWork, .codexPersonal] {
      let removed = try request(subscription).removedEnvironmentPrefixes
      for prefix in AgentLaunchResolver.removedEnvironmentPrefixes {
        XCTAssertTrue(removed.contains(prefix), "\(subscription): \(prefix)")
      }
      for name in BillingEnvironment.names {
        XCTAssertTrue(removed.contains(name), "\(subscription): \(name)")
      }
    }
  }

  /// Fail closed: no binary, or an account this Mac does not have, starts nothing.
  func testAMissingBinaryOrAccountThrows() {
    XCTAssertThrowsError(try request(.codexWork)) { error in
      XCTAssertEqual(error as? AgentLaunchError, .unsupportedSubscription(.codexWork))
    }
    let noClaude = AgentToolchain(
      claudeExecutablePath: "", claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
      codexExecutablePath: "", codexHomeByWorkspace: [:])
    XCTAssertThrowsError(
      try AgentSignInResolver(toolchain: noClaude).request(subscription: .claudePersonal, projectDirectory: "/private/tmp/repo")
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .missingExecutablePath(.claude))
    }
  }

  /// The pane's label names the account, so a sign-in pane is never mistaken for an agent.
  func testTheLabelNamesTheAccount() {
    XCTAssertEqual(AgentSignInResolver.label(for: .claudePersonal), "sign in · claude·personal")
    XCTAssertEqual(AgentSignInResolver.label(for: .codexWork), "sign in · codex·work")
  }
}
