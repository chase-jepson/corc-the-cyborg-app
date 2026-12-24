import XCTest
import SessionAllocation
@testable import OrchestrationCore

/// Launch-picker seeding. Both launch views started with `workspace = .personal` — an invalid selection
/// on a Mac where that provider has no personal account — and kept Launch enabled when the provider had
/// no accounts at all. These pin the seeding rule and the disabled-Launch reason.
final class AgentLaunchAvailabilityTests: XCTestCase {
  private func makeToolchain(
    claudeExecutable: String = "/private/tmp/bin/claude",
    claudeHomes: [Workspace: String] = [.personal: "/private/tmp/.claude"],
    codexExecutable: String = "/private/tmp/bin/codex",
    codexHomes: [Workspace: String] = [.personal: "/private/tmp/.codex"]
  ) -> AgentToolchain {
    AgentToolchain(
      claudeExecutablePath: claudeExecutable, claudeConfigDirByWorkspace: claudeHomes,
      codexExecutablePath: codexExecutable, codexHomeByWorkspace: codexHomes)
  }

  // MARK: workspaceSelection

  func testSeedsFirstAvailableAccountWhenNoneSelected() {
    let toolchain = makeToolchain(claudeHomes: [.work: "/private/tmp/.claude-work"])
    XCTAssertEqual(toolchain.workspaceSelection(for: .claude, keeping: nil), .work)
  }

  func testReplacesASelectionThatIsNotAvailable() {
    let toolchain = makeToolchain(claudeHomes: [.work: "/private/tmp/.claude-work"])
    XCTAssertEqual(toolchain.workspaceSelection(for: .claude, keeping: .personal), .work)
  }

  func testKeepsASelectionThatIsStillAvailable() {
    let toolchain = makeToolchain(
      claudeHomes: [.personal: "/private/tmp/.claude", .work: "/private/tmp/.claude-work"])
    XCTAssertEqual(toolchain.workspaceSelection(for: .claude, keeping: .work), .work)
  }

  func testSelectsNothingWhenProviderHasNoAccounts() {
    let toolchain = makeToolchain(codexHomes: [:])
    XCTAssertNil(toolchain.workspaceSelection(for: .codex, keeping: .personal))
  }

  // MARK: launchBlockedReason

  func testNoReasonWhenProviderCanLaunch() {
    XCTAssertNil(makeToolchain().launchBlockedReason(for: .claude))
  }

  func testMissingBinaryBlocksLaunchAsNotInstalled() {
    let toolchain = makeToolchain(codexExecutable: "")
    XCTAssertEqual(toolchain.launchBlockedReason(for: .codex), "Codex isn't installed on this Mac.")
  }

  func testNoAccountsBlocksLaunchAsNoAccountSetUp() {
    let toolchain = makeToolchain(claudeHomes: [:])
    XCTAssertEqual(toolchain.launchBlockedReason(for: .claude), "No Claude account is set up on this Mac.")
  }
}
