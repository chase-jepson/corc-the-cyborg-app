import Foundation
import PlaybookRunner
import XCTest

/// PB2a issue 4 (plan §3.4, A4, O4): the audit child's environment.
final class AuditEnvironmentTests: XCTestCase {
  private let home = "/private/tmp/commandos-test/home"
  private let copy = URL(fileURLWithPath: "/private/tmp/commandos-test/repo.worktrees/playbook-security")

  private func environment(
    _ base: [String: String], configHome: String = "/private/tmp/commandos-test/home/.claude",
    defaultHome: String? = "/private/tmp/commandos-test/home/.claude"
  ) throws -> [String: String] {
    try AuditEnvironment.claude(base: base, configHome: configHome, defaultConfigHome: defaultHome, launchDirectory: copy)
  }

  /// ⟲ A4: no API key, auth token, base URL or cloud switch reaches a run — with one, `claude -p`
  /// bills API credit the usage guard cannot see.
  func testNoBillingVariableReachesARun() throws {
    let billing = [
      "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_CUSTOM_HEADERS", "ANTHROPIC_MODEL",
      "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_OAUTH_TOKEN",
      "OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN",
    ]
    let base = Dictionary(uniqueKeysWithValues: billing.map { ($0, "dummy") }).merging(["HOME": home]) { a, _ in a }
    let result = try environment(base)
    for name in billing {
      XCTAssertNil(result[name], name)
    }
  }

  /// ⟲ The default home (`~/.claude`) gets NO `CLAUDE_CONFIG_DIR`, not even an inherited one, or
  /// Claude reads another Keychain entry and looks signed out.
  func testTheDefaultHomeGetsNoConfigDirEvenAnInheritedOne() throws {
    let result = try environment(["HOME": home, "CLAUDE_CONFIG_DIR": "/private/tmp/commandos-test/other"])
    XCTAssertNil(result["CLAUDE_CONFIG_DIR"])
    let spelledDifferently = try environment(
      ["HOME": home], configHome: "/private/tmp/commandos-test/home/.claude/",
      defaultHome: "/private/tmp/commandos-test/home/./.claude")
    XCTAssertNil(spelledDifferently["CLAUDE_CONFIG_DIR"])
  }

  func testAnotherAccountGetsItsConfigDir() throws {
    let result = try environment(
      ["HOME": home, "CLAUDE_CONFIG_DIR": "/private/tmp/commandos-test/other", "CODEX_HOME": "/private/tmp/x"],
      configHome: "/private/tmp/commandos-test/work-claude")
    XCTAssertEqual(result["CLAUDE_CONFIG_DIR"], "/private/tmp/commandos-test/work-claude")
    XCTAssertNil(result["CODEX_HOME"])
  }

  /// ⟲ Host-session markers and `GIT_*` go, as for an interactive launch.
  func testHostSessionMarkersAndGitVariablesGo() throws {
    let markers = [
      "GIT_DIR", "GIT_ASKPASS", "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_PID",
      "CLAUDE_EFFORT", "CLAUDE_PLUGIN_DATA", "AI_AGENT", "VSCODE_GIT_IPC_HANDLE", "TERM_PROGRAM", "CODEX_COMPANION_SESSION_ID",
      "CODEX_SANDBOX", "CODEX_THREAD_ID", "NoDefaultCurrentDirectoryInExePath", "COMMANDOS_AGENT_SESSION",
    ]
    let base = Dictionary(uniqueKeysWithValues: markers.map { ($0, "inherited") }).merging(["HOME": home]) { a, _ in a }
    let result = try environment(base)
    for name in markers where name != "COMMANDOS_AGENT_SESSION" {
      XCTAssertNil(result[name], name)
    }
  }

  /// ⟲ The real HOME and PATH stay (Keychain sign-in); the marker, the memory off-switch (O4) and the
  /// copy's working folder are set.
  func testTheRealHomeStaysAndTheAuditVariablesAreSet() throws {
    let result = try environment(["HOME": home, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "PWD": "/elsewhere"])
    XCTAssertEqual(result["HOME"], home)
    XCTAssertEqual(result["PATH"], "/usr/bin:/bin")
    XCTAssertEqual(result["LANG"], "en_US.UTF-8")
    XCTAssertEqual(result["COMMANDOS_AGENT_SESSION"], "1")
    XCTAssertEqual(result["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "1")
    XCTAssertEqual(result["PWD"], copy.path)
  }

  /// ⟲ PP3 #3: the run's tag is set; an inherited one never reaches a run (a stale tag would let
  /// the sweep take this run for another), and the `--version` check, which is no audit, gets none.
  func testOnlyTheRunsOwnTagIsSet() throws {
    let base = ["HOME": home, AuditEnvironment.runTagVariable: "inherited"]
    let tagged = try AuditEnvironment.claude(
      base: base, configHome: "/private/tmp/commandos-test/home/.claude", defaultConfigHome: nil, launchDirectory: copy,
      runTag: "run-tag")
    XCTAssertEqual(tagged[AuditEnvironment.runTagVariable], "run-tag")
    XCTAssertNil(try environment(base)[AuditEnvironment.runTagVariable])
    XCTAssertNil(AuditEnvironment.stripped(base)[AuditEnvironment.runTagVariable])
  }

  func testNoHomeIsRefused() {
    XCTAssertThrowsError(try environment(["PATH": "/usr/bin"])) { error in
      XCTAssertEqual(error as? AuditCommandError, .homeMissing)
    }
  }

  /// Real data: applied to the base PB0 recorded (the lane shell plus a dummy API key, names only),
  /// the rules keep exactly the names PB0's proved runs C2 and C3 received — plus the memory
  /// off-switch O4 added after PB0.
  func testPB0sRecordedBaseGivesPB0sProvedChildNames() throws {
    let names = try PB0Evidence.json("v2-a4-env-key-names.json")
    let base = try XCTUnwrap(names["base_names_with_dummy_key"] as? [String])
    let child = try XCTUnwrap((names["c2"] as? [String: Any])?["child_env_names"] as? [String])
    let baseEnvironment = Dictionary(uniqueKeysWithValues: base.map { ($0, "value") })

    let result = try environment(baseEnvironment)

    XCTAssertEqual(Set(result.keys), Set(child).union(["CLAUDE_CODE_DISABLE_AUTO_MEMORY"]))
    XCTAssertNil(result["ANTHROPIC_API_KEY"])
  }
}
