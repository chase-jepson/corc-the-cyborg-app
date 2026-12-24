import XCTest
import SessionAllocation
@testable import OrchestrationCore

/// Machine discovery for the live-agent toolchain: which binary to run and which accounts exist on THIS
/// Mac. Pure — the filesystem is a predicate seam, so these tests never touch disk. Motivated by the
/// 2026-09-23 Mac move: the new Mac installs claude under nvm (not ~/.local/bin) and has only the
/// personal accounts, so a hardcoded 4-account toolchain offered Work accounts that do not exist.
final class AgentToolchainDiscoveryTests: XCTestCase {
  // MARK: firstExecutable

  func testFirstExecutablePicksFirstCandidateThatIsExecutable() {
    let path = AgentToolchainDiscovery.firstExecutable(
      in: ["/a/claude", "/b/claude", "/c/claude"], isExecutable: { $0 != "/a/claude" })
    XCTAssertEqual(path, "/b/claude")
  }

  func testFirstExecutableReturnsEmptyWhenNoneExistSoResolverFailsClosed() {
    let path = AgentToolchainDiscovery.firstExecutable(
      in: ["/a/claude", "/b/claude"], isExecutable: { _ in false })
    XCTAssertEqual(path, "")
  }

  // MARK: nvmCandidates

  func testNvmCandidatesOrderNewestNodeVersionFirstByNumberNotText() {
    let candidates = AgentToolchainDiscovery.nvmCandidates(
      nodeVersionDirectories: ["v9.11.2", "v24.3.0", "v24.21.0", "not-a-version"],
      nvmNodeRoot: "/nvm/versions/node", binaryName: "claude")
    XCTAssertEqual(
      candidates,
      [
        "/nvm/versions/node/v24.21.0/bin/claude",
        "/nvm/versions/node/v24.3.0/bin/claude",
        "/nvm/versions/node/v9.11.2/bin/claude",
      ])
  }

  // MARK: existingHomes

  func testExistingHomesDropsAccountsWhoseConfigHomeIsMissing() {
    let homes = AgentToolchainDiscovery.existingHomes(
      [.personal: "/h/.claude", .work: "/h/.claude-work"], exists: { $0 == "/h/.claude" })
    XCTAssertEqual(homes, [.personal: "/h/.claude"])
  }

  // MARK: AgentToolchain.workspaces(for:)

  func testWorkspacesListsOnlyConfiguredAccountsPerProviderInStableOrder() {
    let toolchain = AgentToolchain(
      claudeExecutablePath: "/claude",
      claudeConfigDirByWorkspace: [.work: "/cw", .personal: "/cp"],
      codexExecutablePath: "/codex",
      codexHomeByWorkspace: [.personal: "/xp"])
    XCTAssertEqual(toolchain.workspaces(for: .claude), [.personal, .work])
    XCTAssertEqual(toolchain.workspaces(for: .codex), [.personal])
  }

  func testWorkspacesIsEmptyWhenProviderExecutableIsMissing() {
    let toolchain = AgentToolchain(
      claudeExecutablePath: "",
      claudeConfigDirByWorkspace: [.personal: "/cp"],
      codexExecutablePath: "/codex",
      codexHomeByWorkspace: [.personal: "/xp"])
    XCTAssertEqual(toolchain.workspaces(for: .claude), [])
  }

  // MARK: AgentToolchain.accounts

  /// ⟲ Every account the toolchain reports, provider by provider in `Workspace` order, each with its
  /// own binary and config home — four here, so nothing can hardcode two.
  func testAccountsListsEveryConfiguredAccountWithItsBinaryAndHome() {
    let toolchain = AgentToolchain(
      claudeExecutablePath: "/claude",
      claudeConfigDirByWorkspace: [.work: "/cw", .personal: "/cp"],
      codexExecutablePath: "/codex",
      codexHomeByWorkspace: [.work: "/xw", .personal: "/xp"])
    XCTAssertEqual(
      toolchain.accounts,
      [
        AgentAccount(subscription: .claudePersonal, executablePath: "/claude", configHome: "/cp"),
        AgentAccount(subscription: .claudeWork, executablePath: "/claude", configHome: "/cw"),
        AgentAccount(subscription: .codexPersonal, executablePath: "/codex", configHome: "/xp"),
        AgentAccount(subscription: .codexWork, executablePath: "/codex", configHome: "/xw"),
      ])
  }

  /// ⟲ A provider whose binary is missing has no accounts — the same rule as the launch pickers.
  func testAccountsSkipAProviderWithNoBinary() {
    let toolchain = AgentToolchain(
      claudeExecutablePath: "",
      claudeConfigDirByWorkspace: [.personal: "/cp"],
      codexExecutablePath: "/codex",
      codexHomeByWorkspace: [.personal: "/xp"])
    XCTAssertEqual(toolchain.accounts.map(\.subscription), [.codexPersonal])
  }
}
