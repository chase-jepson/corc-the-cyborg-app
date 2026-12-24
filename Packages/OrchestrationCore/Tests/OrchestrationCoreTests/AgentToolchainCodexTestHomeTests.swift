import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// CX0, A9: with a Codex test home, every Codex child Corc starts gets it as `CODEX_HOME`, and the owner's homes
/// are gone from the toolchain. The children of an account read `codexHomeByWorkspace` and `accounts` (the panes,
/// the sign-in pane, the notice check; usage, sign-in checks, Corc's answers and playbooks through `accounts`); the
/// ones that run for no account read `codexCheckEnvironment` (`--version`, `--help`). Without one, nothing changes.
/// The App's wiring of each child is pinned in CommandOSShell's `CodexTestHomeSourceTests`.
final class AgentToolchainCodexTestHomeTests: XCTestCase {
  private static let testHome = "/private/tmp/cx0-fixture/codex-test-home"
  private static let base = ["PATH": "/usr/bin:/bin", "HOME": "/private/tmp/cx0-fixture/home", "CODEX_HOME": "/elsewhere"]

  private func toolchain(testHome: String?) -> AgentToolchain {
    AgentToolchain(
      claudeExecutablePath: "/private/tmp/cx0-fixture/claude",
      claudeConfigDirByWorkspace: [.personal: "/private/tmp/cx0-fixture/claude-personal"],
      codexExecutablePath: "/private/tmp/cx0-fixture/codex",
      codexHomeByWorkspace: [.personal: "/private/tmp/cx0-fixture/real-codex", .work: "/private/tmp/cx0-fixture/real-work"],
      codexTestHome: testHome)
  }

  /// ⟲ A test home is the one Codex account, whatever map the toolchain is given: the personal one at that folder;
  /// the work account is gone from the map, from `accounts` and from the pickers.
  func testATestHomeIsTheOneCodexAccount() {
    let toolchain = toolchain(testHome: Self.testHome)
    XCTAssertEqual(toolchain.codexHomeByWorkspace, [.personal: Self.testHome])
    XCTAssertEqual(
      toolchain.accounts.filter { $0.subscription.provider == .codex },
      [AgentAccount(subscription: .codexPersonal, executablePath: "/private/tmp/cx0-fixture/codex", configHome: Self.testHome)])
    XCTAssertEqual(toolchain.workspaces(for: .codex), [.personal])
    // Claude is untouched.
    XCTAssertEqual(toolchain.claudeConfigDirByWorkspace, [.personal: "/private/tmp/cx0-fixture/claude-personal"])
  }

  /// ⟲ (MED-1) A test home's toolchain skips the real Codex homes it is given in `.codex` layers; any other toolchain
  /// skips nothing, even when it is given some.
  func testOnlyATestHomeSkipsTheRealHomesLayers() {
    let homes = ["/private/tmp/cx0-fixture/real-codex"]
    let withHome = AgentToolchain(
      claudeExecutablePath: "", claudeConfigDirByWorkspace: [:], codexExecutablePath: "", codexHomeByWorkspace: [:],
      codexTestHome: Self.testHome, realCodexHomes: homes)
    XCTAssertEqual(withHome.codexLayerSkip, CodexLayerSkip(realHomes: homes))
    let without = AgentToolchain(
      claudeExecutablePath: "", claudeConfigDirByWorkspace: [:], codexExecutablePath: "", codexHomeByWorkspace: [:],
      realCodexHomes: homes)
    XCTAssertEqual(without.codexLayerSkip, .none)
  }

  /// ⟲ Without a test home the map, the accounts and every check's environment stay as they are.
  func testWithoutATestHomeNothingChanges() {
    let toolchain = toolchain(testHome: nil)
    XCTAssertNil(toolchain.codexTestHome)
    XCTAssertEqual(
      toolchain.codexHomeByWorkspace,
      [.personal: "/private/tmp/cx0-fixture/real-codex", .work: "/private/tmp/cx0-fixture/real-work"])
    XCTAssertEqual(toolchain.codexCheckEnvironment(Self.base), Self.base)
    XCTAssertEqual(toolchain.versionCheckEnvironment(.codex, Self.base), Self.base)
    XCTAssertEqual(toolchain.versionCheckEnvironment(.claude, Self.base), Self.base)
  }

  /// ⟲ The checks that run for no account get the test home over whatever `CODEX_HOME` they were given; Claude's
  /// version check is untouched.
  func testTheChecksGetTheTestHome() {
    let toolchain = toolchain(testHome: Self.testHome)
    var expected = Self.base
    expected["CODEX_HOME"] = Self.testHome
    XCTAssertEqual(toolchain.codexCheckEnvironment(Self.base), expected)
    XCTAssertEqual(toolchain.versionCheckEnvironment(.codex, Self.base), expected)
    XCTAssertEqual(toolchain.versionCheckEnvironment(.claude, Self.base), Self.base)
  }

  /// ⟲ A Codex pane and the Codex sign-in pane launch with the test home; the work account can't launch at all.
  func testThePaneAndTheSignInPaneGetTheTestHome() throws {
    let toolchain = toolchain(testHome: Self.testHome)
    let pane = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexPersonal, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched,
      automation: nil)
    XCTAssertEqual(pane.environmentOverrides["CODEX_HOME"], Self.testHome)
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: toolchain).resolve(
        subscription: .codexWork, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched,
        automation: nil)
    ) { XCTAssertEqual($0 as? AgentLaunchError, .unsupportedSubscription(.codexWork)) }
    let signIn = try AgentSignInResolver(toolchain: toolchain).request(
      subscription: .codexPersonal, projectDirectory: "/private/tmp/repo")
    XCTAssertEqual(signIn.environmentOverrides["CODEX_HOME"], Self.testHome)
    XCTAssertThrowsError(
      try AgentSignInResolver(toolchain: toolchain).request(subscription: .codexWork, projectDirectory: "/private/tmp/repo"))
  }

  /// ⟲ The version check a launch runs (`AgentCLIChecks`) gets the environment the toolchain gives it: the runner
  /// sees the test home.
  func testTheVersionCheckRunsWithTheTestHome() {
    let seen = SeenEnvironments()
    let checks = AgentCLIChecks(run: { _, _, environment in
      seen.add(environment)
      return (0, "codex-cli 0.164.0\n")
    })
    let toolchain = toolchain(testHome: Self.testHome)
    XCTAssertEqual(
      checks.version(
        executablePath: toolchain.codexExecutablePath, environment: toolchain.versionCheckEnvironment(.codex, Self.base)),
      "codex-cli 0.164.0")
    XCTAssertEqual(seen.all.map { $0["CODEX_HOME"] }, [Self.testHome])
  }

  /// ⟲ `codex --help` (`CodexCLIProbe`) runs with the environment it is given: a fake CLI offers `--no-daemon`
  /// only when its `CODEX_HOME` is the test home. Without the environment it inherits this process's (control).
  func testTheHelpProbeRunsWithTheTestHome() throws {
    let folder = URL(fileURLWithPath: "/private/tmp/cx0-help-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let codex = folder.appendingPathComponent("codex")
    try """
      #!/bin/zsh -f
      if [[ "$CODEX_HOME" == '\(Self.testHome)' ]]; then print -- '      --no-daemon'; else print -- '      --other'; fi
      """.write(to: codex, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
    let toolchain = toolchain(testHome: Self.testHome)

    let probed = CodexCLIProbe(environment: toolchain.codexCheckEnvironment(Self.base)).options(executablePath: codex.path)
    XCTAssertEqual(probed, CodexCLIOptions(launchOffersNoDaemon: true, resumeOffersNoDaemon: true))
    XCTAssertEqual(
      CodexCLIProbe().options(executablePath: codex.path),
      CodexCLIOptions(launchOffersNoDaemon: false, resumeOffersNoDaemon: false), "this process has no test home")
  }
}

/// The environments a fake runner saw, from any thread.
private final class SeenEnvironments: @unchecked Sendable {
  private let lock = NSLock()
  private var environments: [[String: String]] = []

  func add(_ environment: [String: String]) { lock.withLock { environments.append(environment) } }
  var all: [[String: String]] { lock.withLock { environments } }
}
