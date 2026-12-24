import Foundation
import XCTest

@testable import OrchestrationCore

/// review-f2 B11: a Codex launch gets no `commandos` server when the user's Codex config may define one —
/// Codex would merge our `-c` keys into the user's table. Every layer Codex reads counts; unknown counts
/// as defined.
final class CodexMCPServerCheckTests: XCTestCase {
  private let home = "/private/tmp/fixtures/codex-home"
  private let launch = "/private/tmp/fixtures/repo/sub"
  private let defines = "[mcp_servers.commandos]\ncommand = \"theirs\"\n"
  private let plain = "model = \"gpt-6-sol\"\n[mcp_servers.github]\ncommand = \"npx\"\n"

  private func check(
    _ files: [String: ClaudeMCPServerCheck.FileRead], managed: Bool = false, realPath: String? = nil,
    present: Set<String> = []
  ) -> ClaudeMCPServerCheck.Finding {
    CodexMCPServerCheck.check(
      serverName: "commandos", codexHome: home, launchDirectory: launch, realPath: { _ in realPath },
      read: { files[$0] ?? .missing }, hasManagedPreferences: { managed }, isPresent: { present.contains($0) })
  }

  private func text(_ string: String) -> ClaudeMCPServerCheck.FileRead { .contents(Data(string.utf8)) }

  /// ⟲ The account's own `config.toml` (in its CODEX_HOME) defining the table: defined. Without it: none.
  func testTheAccountsConfigCounts() {
    XCTAssertEqual(check(["\(home)/config.toml": text(defines)]), .defined(path: "\(home)/config.toml"))
    XCTAssertEqual(check(["\(home)/config.toml": text(plain)]), .none)
    XCTAssertEqual(check([:]), .none)
  }

  /// ⟲ A `commandos` table anywhere in a key path counts — under a profile too, which only `--profile`
  /// (never passed) would use: the safe side.
  func testATableUnderAProfileCountsToo() {
    let user = "\(home)/config.toml"
    XCTAssertEqual(check([user: text("[profiles.fast.mcp_servers.commandos]\nenv = { A = \"1\" }\n")]), .defined(path: user))
    XCTAssertEqual(check([user: text("[profiles.fast.mcp_servers.github]\ncommand = \"commandos\"\n")]), .none)
  }

  /// ⟲ The system files and the managed preferences count; one that can't be read is unknown.
  func testTheSystemLayersCount() {
    XCTAssertEqual(check(["/etc/codex/config.toml": text(defines)]), .defined(path: "/etc/codex/config.toml"))
    XCTAssertEqual(
      check(["/etc/codex/managed_config.toml": text(defines)]), .defined(path: "/etc/codex/managed_config.toml"))
    XCTAssertEqual(
      check(["/etc/codex/requirements.toml": .unreadable]), .unknown(path: "/etc/codex/requirements.toml"))
    XCTAssertEqual(check([:], managed: true), .unknown(path: "com.openai.codex"))
  }

  /// ⟲ (review-cx L1) An enterprise account's cached cloud config bundle in its CODEX_HOME may define the
  /// table too: when the cache is there the answer is unknown, never read or decoded.
  func testACloudConfigBundleCacheIsUnknown() {
    let cache = "\(home)/cloud-config-bundle-cache.json"
    XCTAssertEqual(check(["\(home)/config.toml": text(plain)], present: [cache]), .unknown(path: cache))
    XCTAssertEqual(check(["\(home)/config.toml": text(plain)], present: ["\(launch)/cloud-config-bundle-cache.json"]), .none)
  }

  /// ⟲ (review-cx L1) The same through the real lookup with a scratch CODEX_HOME: a cache file (any
  /// content) is "couldn't check"; without it the plain config reads as none.
  func testTheRealLookupSeesTheCloudConfigCache() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-cloudcache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
    let launch = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
    try Data(plain.utf8).write(to: codexHome.appendingPathComponent("config.toml"))
    let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)
    XCTAssertEqual(lookups.codexServer(codexHome: codexHome.path, launchDirectory: launch.path, waitingUpTo: 2), .none)

    try Data("{}".utf8).write(to: codexHome.appendingPathComponent("cloud-config-bundle-cache.json"))
    let other = launch.appendingPathComponent("other", isDirectory: true).path

    XCTAssertEqual(lookups.codexServer(codexHome: codexHome.path, launchDirectory: other, waitingUpTo: 2), .unchecked)
    XCTAssertTrue(CodexMCPServerCheck.isPresent(codexHome.appendingPathComponent("cloud-config-bundle-cache.json").path))
    XCTAssertFalse(CodexMCPServerCheck.isPresent(codexHome.appendingPathComponent("missing.json").path))
  }

  /// ⟲ A project's `.codex/config.toml` counts — the launch folder's own or any folder above it (a git
  /// root's, trusted or not) — at the launch folder's real path and as given.
  func testProjectLayersCountFromTheLaunchFolderUp() {
    let own = "\(launch)/.codex/config.toml"
    let root = "/private/tmp/fixtures/repo/.codex/config.toml"
    XCTAssertEqual(check([own: text(defines)]), .defined(path: own))
    XCTAssertEqual(check([root: text(defines)]), .defined(path: root))
    let real = "/private/var/folders/xy/repo/sub/.codex/config.toml"
    XCTAssertEqual(check([real: text(defines)], realPath: "/private/var/folders/xy/repo/sub"), .defined(path: real))
  }

  /// ⟲ A config that isn't TOML, isn't UTF-8 or can't be read is unknown: counted as defined.
  func testWhatCannotBeReadIsUnknown() {
    let user = "\(home)/config.toml"
    XCTAssertEqual(check([user: text("[mcp_servers.commandos")]), .unknown(path: user))
    XCTAssertEqual(check([user: .contents(Data([0xFF, 0xFE, 0x00]))]), .unknown(path: user))
    XCTAssertEqual(check([user: .unreadable]), .unknown(path: user))
    XCTAssertTrue(check([user: .unreadable]).mayDefineServer)
  }

  /// The real reader: a regular file only, capped; a folder or a FIFO in its place is unreadable.
  func testTheFileReaderTakesRegularFilesOnly() throws {
    let folder = URL(fileURLWithPath: "/private/tmp/commandos-codex-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("config.toml")
    try Data(defines.utf8).write(to: file)
    XCTAssertEqual(CodexMCPServerCheck.readFile(file.path), .contents(Data(defines.utf8)))
    XCTAssertEqual(CodexMCPServerCheck.readFile(folder.appendingPathComponent("missing").path), .missing)
    XCTAssertEqual(CodexMCPServerCheck.readFile(folder.path), .unreadable)
    let fifo = folder.appendingPathComponent("fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    XCTAssertEqual(CodexMCPServerCheck.readFile(fifo), .unreadable)
  }
}
