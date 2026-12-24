import Foundation
import XCTest

@testable import OrchestrationCore

/// MED-4, fail closed: does the user's own Claude setup already have an MCP server named `commandos`? Files are
/// handed in by path, so nothing on this Mac is read.
final class ClaudeMCPServerCheckTests: XCTestCase {
  private static let launch = "/private/tmp/work/repo/app"
  private static let account = "/private/tmp/home/.claude"

  private func check(_ files: [String: ClaudeMCPServerCheck.FileRead], isDefault: Bool = true) -> ClaudeMCPServerCheck.Finding {
    ClaudeMCPServerCheck.check(
      serverName: "commandos", launchDirectory: Self.launch, accountConfigDirectory: Self.account,
      isDefaultAccount: isDefault, realPath: { _ in nil }
    ) { files[$0] ?? .missing }
  }

  private func json(_ object: Any) -> ClaudeMCPServerCheck.FileRead {
    .contents(try! JSONSerialization.data(withJSONObject: object))
  }

  /// ⟲ A user-scope server in `~/.claude.json` (beside the default account's `~/.claude`) is found.
  func testAUserScopeServerIsFound() {
    let path = "/private/tmp/home/.claude.json"
    XCTAssertEqual(check([path: json(["mcpServers": ["commandos": ["command": "x"]]])]), .defined(path: path))
  }

  /// ⟲ (MF2) A local-scope server is found under ANY project key: Claude keys it by the physical path it
  /// was added in, which need not be the spelling of the launch folder.
  func testALocalScopeServerOfAnyProjectIsFound() {
    let path = "/private/tmp/home/.claude.json"
    let parent = json(["projects": ["/private/tmp/work/repo": ["mcpServers": ["commandos": [:]]]]])
    XCTAssertEqual(check([path: parent]), .defined(path: path))
    let other = json(["projects": ["/tmp/Elsewhere": ["mcpServers": ["commandos": [:]]], "/x": [:]]])
    XCTAssertEqual(check([path: other]), .defined(path: path))
    let none = json(["projects": ["/private/tmp/work/repo": ["mcpServers": ["github": [:]]]]])
    XCTAssertEqual(check([path: none]), .none)
  }

  /// ⟲ (MF2) The `.mcp.json` walk starts at the launch folder's real path: a project reached through a
  /// link is still checked where its files are.
  func testTheProjectFileWalkUsesTheRealLaunchFolder() throws {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-mcp-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let real = root.appendingPathComponent("real/repo/app")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("real"))
    let projectFile = root.appendingPathComponent("real/repo/.mcp.json").path
    let found = ClaudeMCPServerCheck.check(
      serverName: "commandos", launchDirectory: root.appendingPathComponent("link/repo/app").path,
      accountConfigDirectory: Self.account, isDefaultAccount: false
    ) { $0 == projectFile ? self.json(["mcpServers": ["commandos": [:]]]) : .missing }
    XCTAssertEqual(found, .defined(path: projectFile))
  }

  /// ⟲ A check that runs out of time is unknown — no pre-approval — never "none".
  func testALookUpThatRunsOutOfTimeIsUnknown() {
    let finding = ClaudeMCPServerCheck.lookUp(
      serverName: "commandos", launchDirectory: Self.launch, accountConfigDirectory: Self.account, isDefaultAccount: true,
      timeout: 0.05
    ) { _ in
      Thread.sleep(forTimeInterval: 0.5)
      return .missing
    }
    XCTAssertEqual(finding, .unknown(path: Self.launch))
    XCTAssertTrue(finding.mayDefineServer)
  }

  /// ⟲ A project `.mcp.json` in the launch folder or above it, and the managed file, are found.
  func testProjectAndManagedFilesAreFound() {
    let project = "/private/tmp/work/repo/.mcp.json"
    XCTAssertEqual(check([project: json(["mcpServers": ["commandos": [:]]])]), .defined(path: project))
    let managed = ClaudeMCPServerCheck.managedPath
    XCTAssertEqual(check([managed: json(["mcpServers": ["commandos": [:]]])]), .defined(path: managed))
  }

  /// ⟲ A file that can't be read or isn't JSON counts as defined (fail closed); a missing one doesn't.
  func testUnreadableOrBrokenFilesFailClosed() {
    let path = "/private/tmp/home/.claude.json"
    XCTAssertEqual(check([path: .unreadable]), .unknown(path: path))
    XCTAssertEqual(check([path: .contents(Data("{not json".utf8))]), .unknown(path: path))
    XCTAssertTrue(check([path: .unreadable]).mayDefineServer)
    XCTAssertEqual(check([:]), .none)
    XCTAssertFalse(check([:]).mayDefineServer)
  }

  /// Other servers, and other accounts' files, don't count. A CLAUDE_CONFIG_DIR account reads its own
  /// `.claude.json` only.
  func testOtherServersAndOtherAccountsDontCount() {
    let path = "/private/tmp/home/.claude.json"
    XCTAssertEqual(check([path: json(["mcpServers": ["github": [:]]])]), .none)
    XCTAssertEqual(check([path: json(["mcpServers": ["commandos": [:]]])], isDefault: false), .none)
    let own = "/private/tmp/home/.claude/.claude.json"
    XCTAssertEqual(check([own: json(["mcpServers": ["commandos": [:]]])], isDefault: false), .defined(path: own))
  }

  /// A missing file reads as missing; a real one as its bytes (a scratch file under /private/tmp).
  func testReadFileTellsMissingFromContents() throws {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-mcp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertEqual(ClaudeMCPServerCheck.readFile(folder.appendingPathComponent("none.json").path), .missing)
    let file = folder.appendingPathComponent("a.json")
    try Data("{}".utf8).write(to: file)
    XCTAssertEqual(ClaudeMCPServerCheck.readFile(file.path), .contents(Data("{}".utf8)))
  }
}
