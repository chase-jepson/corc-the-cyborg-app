import XCTest
@testable import UsageCore

/// A1 argv pin, A2 environment strip (with the default-folder rule), A4 missing folder.
final class ProbeCommandTests: XCTestCase {
  private let workingDirectory = URL(fileURLWithPath: "/private/tmp/usage-probe")
  private let defaultDir = "/private/tmp/home/.claude"
  private let baseEnvironment = [
    "PATH": "/usr/bin:/bin", "HOME": "/private/tmp/home", "LANG": "en_US.UTF-8",
    "GIT_DIR": "/private/tmp/repo/.git", "GIT_WORK_TREE": "/private/tmp/repo",
    "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SSE_PORT": "1234",
    "CLAUDE_CONFIG_DIR": "/private/tmp/foreign-account", "CODEX_HOME": "/private/tmp/foreign-codex",
  ]

  private func claude(configDir: String, exists: Bool = true) throws(UsageFailure) -> ProbeCommand {
    try ClaudeUsageProbeCommand.make(
      executablePath: "/private/tmp/bin/claude", configDir: configDir, defaultConfigDir: defaultDir,
      baseEnvironment: baseEnvironment, workingDirectory: workingDirectory, directoryExists: { _ in exists })
  }

  /// ⟲ A1: every hook/MCP/persistence flag is present, exactly.
  func testClaudeArgvPinsEveryA1Flag() throws {
    let command = try claude(configDir: "/private/tmp/work/.claude")
    XCTAssertEqual(
      command.arguments,
      [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--model", "haiku", "--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config", "--no-chrome",
        "--no-session-persistence",
      ])
    XCTAssertEqual(command.executableURL.path, "/private/tmp/bin/claude")
    XCTAssertEqual(command.workingDirectory, workingDirectory)
    XCTAssertEqual(command.timeout, 20)
  }

  func testClaudeRequestIsOneGetUsageControlRequest() throws {
    let command = try claude(configDir: "/private/tmp/work/.claude")
    let text = String(decoding: command.standardInput, as: UTF8.self)
    XCTAssertTrue(text.hasSuffix("\n"))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: command.standardInput) as? [String: Any])
    XCTAssertEqual(object["type"] as? String, "control_request")
    XCTAssertEqual(object["request_id"] as? String, ClaudeUsageParser.requestID)
    let request = try XCTUnwrap(object["request"] as? [String: Any])
    XCTAssertEqual(request["subtype"] as? String, "get_usage")
    XCTAssertEqual(request["skip_behaviors"] as? Bool, true)
    XCTAssertTrue(command.isAnswered(try Fixture.streamLine("claude/get-usage-max-live.json")))
  }

  /// ⟲ A2: GIT_*, CLAUDECODE, CLAUDE_CODE_* and a foreign CLAUDE_CONFIG_DIR are stripped; the
  /// account's own folder is set.
  func testClaudeEnvironmentIsStrippedAndPerAccount() throws {
    let env = try claude(configDir: "/private/tmp/work/.claude").environment
    XCTAssertEqual(env["CLAUDE_CONFIG_DIR"], "/private/tmp/work/.claude")
    for key in env.keys {
      XCTAssertFalse(key.hasPrefix("GIT_"), key)
      XCTAssertFalse(key.hasPrefix("CLAUDE_CODE_"), key)
      XCTAssertNotEqual(key, "CLAUDECODE")
      XCTAssertNotEqual(key, "CODEX_HOME")
    }
    XCTAssertEqual(env["PATH"], "/usr/bin:/bin")
    XCTAssertEqual(env["HOME"], "/private/tmp/home")
    XCTAssertEqual(env["LANG"], "en_US.UTF-8")
  }

  /// ⟲ The default ~/.claude account gets NO CLAUDE_CONFIG_DIR — not even an inherited one.
  func testDefaultClaudeFolderGetsNoConfigDirVariable() throws {
    let env = try claude(configDir: defaultDir + "/").environment
    XCTAssertNil(env["CLAUDE_CONFIG_DIR"])
  }

  /// ⟲ A4: a configured folder that does not exist is never probed.
  func testMissingClaudeFolderIsRefused() {
    XCTAssertThrowsError(try claude(configDir: "/private/tmp/nope/.claude", exists: false)) {
      XCTAssertEqual($0 as? UsageFailure, .configDirMissing)
    }
  }

  func testCodexCommandIsAFreshStdioAppServer() throws {
    let command = try CodexUsageProbeCommand.make(
      executablePath: "/private/tmp/bin/codex", codexHome: "/private/tmp/home/.codex",
      baseEnvironment: baseEnvironment, workingDirectory: workingDirectory, directoryExists: { _ in true })
    XCTAssertEqual(command.arguments, ["app-server", "--stdio"])
    XCTAssertEqual(command.environment["CODEX_HOME"], "/private/tmp/home/.codex")
    XCTAssertNil(command.environment["CLAUDE_CONFIG_DIR"])
    XCTAssertFalse(command.environment.keys.contains { $0.hasPrefix("GIT_") || $0.hasPrefix("CLAUDE") })
    let lines = String(decoding: command.standardInput, as: UTF8.self).split(separator: "\n")
    let methods = try lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])["method"] as? String
    }
    XCTAssertEqual(methods, ["initialize", "initialized", "account/rateLimits/read"])
    XCTAssertTrue(command.isAnswered(try Fixture.streamLine("codex/rate-limits-read-pro.json")))
  }

  func testMissingCodexHomeIsRefused() {
    XCTAssertThrowsError(
      try CodexUsageProbeCommand.make(
        executablePath: "/private/tmp/bin/codex", codexHome: "/private/tmp/none",
        baseEnvironment: [:], workingDirectory: workingDirectory, directoryExists: { _ in false })
    ) { XCTAssertEqual($0 as? UsageFailure, .configDirMissing) }
  }

  func testRealDirectoryCheck() {
    XCTAssertTrue(ProbeFileSystem.directoryExists(NSTemporaryDirectory()))
    XCTAssertFalse(ProbeFileSystem.directoryExists("/private/tmp/usage-core-definitely-missing-\(UUID())"))
  }
}
