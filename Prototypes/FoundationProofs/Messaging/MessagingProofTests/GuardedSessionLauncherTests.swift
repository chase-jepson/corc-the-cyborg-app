import CryptoKit
import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline): the guarded launcher's GUARD layer — isolation refusal, executable hash
/// binding, and the probe-vs-live-leg flag distinction. Proven WITHOUT spawning: `validateGuards`,
/// `childEnvironment`, and `makeConfiguration` never touch a PTY. (The live `launch` runs only in a
/// designated live leg.) This is also the compile-in proof: the launcher references the Task-4
/// `PTYSession.Configuration` + `ProcessIdentity` types, which the Messaging target compiles in (O-11).
final class GuardedSessionLauncherTests: XCTestCase {
  private func makeExecutable(contents: String = "cli") throws -> (path: String, sha256: String) {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("launcher-cli-\(UUID().uuidString)")
    let data = Data(contents.utf8)
    try data.write(to: url)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return (url.path, hash)
  }

  private func makeGuard() -> AccountMatrixGuard {
    AccountMatrixGuard(
      repositoryRoot: "/repo", proofHomeRoot: "/proof-homes",
      dailyDriverHomes: ["/daily/.claude", "/daily/.claude-work", "/daily/.codex"])
  }

  private let realHome = "/proof/tester-home"

  private func makeLauncher(
    proofHome: String, executablePath: String, expectedHash: String, provider: String = "claude"
  ) -> GuardedSessionLauncher {
    GuardedSessionLauncher(
      provider: provider, executablePath: executablePath, expectedExecutableSHA256: expectedHash,
      configHomeVariable: provider == "claude" ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME",
      proofHome: proofHome, realHome: realHome, guardValidator: makeGuard())
  }

  // MARK: - Isolation refusal: a daily-driver proof home is refused BEFORE any spawn.

  func testLauncherRefusesDailyDriverHome() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/daily/.claude", executablePath: exe.path, expectedHash: exe.sha256)
    XCTAssertThrowsError(try launcher.validateGuards()) {
      XCTAssertEqual($0 as? GuardedLaunchError, .isolationRefused)
    }
  }

  // MARK: - Hash binding: a mismatched executable hash is refused BEFORE any spawn.

  func testLauncherRefusesExecutableHashMismatch() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/proof-homes/claude-personal", executablePath: exe.path,
      expectedHash: String(repeating: "0", count: 64))
    XCTAssertThrowsError(try launcher.validateGuards()) {
      XCTAssertEqual($0 as? GuardedLaunchError, .executableHashMismatch)
    }
  }

  func testLauncherValidatesWithMatchingHashAndProofHome() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/proof-homes/claude-personal", executablePath: exe.path, expectedHash: exe.sha256)
    XCTAssertNoThrow(try launcher.validateGuards())
  }

  // MARK: - probe-vs-live-leg flag (#3): cross-session-messaging legs must NOT disable messaging.

  func testCrossSessionMessagingLegOmitsDisableNonessentialFlag() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/proof-homes/claude-personal", executablePath: exe.path, expectedHash: exe.sha256)

    let liveEnv = launcher.childEnvironment(crossSessionMessaging: true)
    XCTAssertNil(
      liveEnv["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"],
      "a cross-session-messaging leg must NOT disable messaging (provider-contracts.md #3)")

    // A non-messaging leg (probe-style) MAY set it.
    let probeEnv = launcher.childEnvironment(crossSessionMessaging: false)
    XCTAssertEqual(probeEnv["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"], "1")

    // Isolation is via CLAUDE_CONFIG_DIR (the proof home); HOME stays the REAL home.
    XCTAssertEqual(liveEnv["CLAUDE_CONFIG_DIR"], "/proof-homes/claude-personal")
    XCTAssertEqual(liveEnv["HOME"], realHome)
  }

  // MARK: - HOME fix: Claude keeps real HOME + isolated CLAUDE_CONFIG_DIR; Codex sets CODEX_HOME.

  func testChildEnvKeepsRealHomeForClaudeAndSetsConfigHomeForBothProviders() throws {
    let exe = try makeExecutable()

    // Claude: CLAUDE_CONFIG_DIR = proof home (isolation), HOME = REAL home (Keychain auth resolves).
    let claude = makeLauncher(
      proofHome: "/proof-homes/claude-work", executablePath: exe.path, expectedHash: exe.sha256,
      provider: "claude")
    let claudeEnv = claude.childEnvironment(crossSessionMessaging: true)
    XCTAssertEqual(claudeEnv["CLAUDE_CONFIG_DIR"], "/proof-homes/claude-work")
    XCTAssertEqual(claudeEnv["HOME"], realHome, "Claude MUST keep the real HOME or Keychain auth fails")
    XCTAssertNotEqual(claudeEnv["HOME"], "/proof-homes/claude-work", "never HOME=proofHome for Claude")

    // Codex: CODEX_HOME = proof home (file-based auth); HOME stays real (Codex is HOME-insensitive).
    let codex = makeLauncher(
      proofHome: "/proof-homes/codex-work", executablePath: exe.path, expectedHash: exe.sha256,
      provider: "codex")
    let codexEnv = codex.childEnvironment(crossSessionMessaging: false)
    XCTAssertEqual(codexEnv["CODEX_HOME"], "/proof-homes/codex-work")
    XCTAssertEqual(codexEnv["HOME"], realHome)
  }

  // MARK: - USER fix: the launched session inherits USER so the Claude Keychain credential resolves.

  func testChildEnvForwardsUserSoClaudeKeychainAuthResolves() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/proof-homes/claude-personal", executablePath: exe.path, expectedHash: exe.sha256)
    let env = launcher.childEnvironment(crossSessionMessaging: true)
    // Without USER the minimal child env reads logged-out (`claude auth status` loggedIn:false — probed).
    let parentUser = try XCTUnwrap(
      ProcessInfo.processInfo.environment["USER"], "the test host must define USER for this proof")
    XCTAssertEqual(
      env["USER"], parentUser,
      "the launcher MUST forward USER — the Claude Keychain credential lookup needs it, else the session launches logged-out")
  }

  // MARK: - Configuration uses the hash-bound executable and the from-scratch env (no spawn).

  func testMakeConfigurationUsesHashBoundExecutableAndScratchEnv() throws {
    let exe = try makeExecutable()
    let launcher = makeLauncher(
      proofHome: "/proof-homes/claude-work", executablePath: exe.path, expectedHash: exe.sha256)
    let config = launcher.makeConfiguration(arguments: ["--version"], crossSessionMessaging: true)
    XCTAssertEqual(config.harnessPath, exe.path, "the config launches the absolute hash-bound executable")
    XCTAssertEqual(config.arguments, ["--version"])
    XCTAssertEqual(config.environment["CLAUDE_CONFIG_DIR"], "/proof-homes/claude-work")
    XCTAssertNil(config.environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"])
  }
}
