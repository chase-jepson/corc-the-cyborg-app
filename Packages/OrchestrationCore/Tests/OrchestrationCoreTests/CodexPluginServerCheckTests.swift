import Foundation
import XCTest

@testable import OrchestrationCore

/// review-cx L2: a Codex plugin may define an MCP server named `commandos` too. Codex 0.161.0 loads an
/// enabled plugin's servers from its copy under `CODEX_HOME/plugins/cache/<marketplace>/<plugin>/<version>`
/// (lane probe, `codex mcp list` over a scratch CODEX_HOME): the `mcpServers` of a `.codex-plugin`,
/// `.claude-plugin` or `.cursor-plugin` manifest — a path or the servers themselves — and its `.mcp.json`;
/// an Agent Plugins `plugin.json` loads `mcp.json`. Every cached plugin and version counts, enabled or
/// not; what can't be listed, read or parsed is unknown, and unknown counts as defined.
final class CodexPluginServerCheckTests: XCTestCase {
  private let home = "/private/tmp/fixtures/codex-home"
  private let launch = "/private/tmp/fixtures/repo"
  private var cache: String { "\(home)/plugins/cache" }
  private var version: String { "\(cache)/mkt/probe/1.0.0" }
  private let server = #"{"command":"theirs","args":[]}"#

  private func check(
    _ files: [String: ClaudeMCPServerCheck.FileRead], folders: [String: CodexMCPServerCheck.FolderList]
  ) -> ClaudeMCPServerCheck.Finding {
    CodexMCPServerCheck.check(
      serverName: "commandos", codexHome: home, launchDirectory: launch, realPath: { _ in nil },
      read: { files[$0] ?? .missing }, hasManagedPreferences: { false }, isPresent: { _ in false },
      listFolders: { folders[$0] ?? .missing })
  }

  /// One marketplace, one plugin, and its versions.
  private func cached(_ versions: [String] = ["1.0.0"]) -> [String: CodexMCPServerCheck.FolderList] {
    [cache: .folders(["mkt"]), "\(cache)/mkt": .folders(["probe"]), "\(cache)/mkt/probe": .folders(versions)]
  }

  private func text(_ string: String) -> ClaudeMCPServerCheck.FileRead { .contents(Data(string.utf8)) }

  /// ⟲ A plugin's `.mcp.json` naming the server — under `mcpServers` or as a bare map — defines it; one
  /// naming only other servers doesn't, and no plugin cache is none.
  func testAPluginsMCPFileCounts() {
    let file = "\(version)/.mcp.json"
    XCTAssertEqual(check([file: text(#"{"mcpServers":{"commandos":\#(server)}}"#)], folders: cached()), .defined(path: file))
    XCTAssertEqual(check([file: text(#"{"commandos":\#(server)}"#)], folders: cached()), .defined(path: file))
    XCTAssertEqual(check([file: text(#"{"mcpServers":{"github":\#(server)}}"#)], folders: cached()), .none)
    XCTAssertEqual(check([:], folders: [:]), .none)
  }

  /// ⟲ A manifest's `mcpServers` counts — the servers themselves (bare or wrapped) or a path to a file of
  /// them, in any of the three manifest folders.
  func testAManifestsServersCount() {
    for folder in [".codex-plugin", ".claude-plugin", ".cursor-plugin"] {
      let manifest = "\(version)/\(folder)/plugin.json"
      XCTAssertEqual(
        check([manifest: text(#"{"name":"probe","mcpServers":{"commandos":\#(server)}}"#)], folders: cached()),
        .defined(path: manifest), folder)
      XCTAssertEqual(
        check([manifest: text(#"{"mcpServers":{"mcpServers":{"commandos":\#(server)}}}"#)], folders: cached()),
        .defined(path: manifest), folder)
      let servers = "\(version)/config/servers.json"
      XCTAssertEqual(
        check(
          [manifest: text(#"{"mcpServers":"./config/servers.json"}"#), servers: text(#"{"mcpServers":{"commandos":\#(server)}}"#)],
          folders: cached()),
        .defined(path: servers), folder)
      XCTAssertEqual(check([manifest: text(#"{"name":"probe","mcpServers":"./none.json"}"#)], folders: cached()), .none, folder)
    }
  }

  /// ⟲ An Agent Plugins plugin's `mcp.json` counts too.
  func testAnAgentPluginsMCPFileCounts() {
    let file = "\(version)/mcp.json"
    XCTAssertEqual(check([file: text(#"{"mcpServers":{"commandos":\#(server)}}"#)], folders: cached()), .defined(path: file))
  }

  /// ⟲ Every cached version counts, not only the one Codex picks (the highest, in the probe).
  func testEveryVersionCounts() {
    let old = "\(cache)/mkt/probe/0.9.0/.mcp.json"
    XCTAssertEqual(
      check([old: text(#"{"mcpServers":{"commandos":\#(server)}}"#)], folders: cached(["1.0.0", "0.9.0"])),
      .defined(path: old))
  }

  /// ⟲ A cache folder that can't be listed, and a manifest or server file that can't be read or isn't a
  /// JSON object, or a manifest `mcpServers` of another kind, is unknown.
  func testWhatCannotBeReadIsUnknown() {
    var unlisted = cached()
    unlisted["\(cache)/mkt"] = .unreadable
    XCTAssertEqual(check([:], folders: unlisted), .unknown(path: "\(cache)/mkt"))
    let file = "\(version)/.mcp.json"
    XCTAssertEqual(check([file: .unreadable], folders: cached()), .unknown(path: file))
    XCTAssertEqual(check([file: text("[1]")], folders: cached()), .unknown(path: file))
    XCTAssertEqual(check([file: text(#"{"mcpServers":"#)], folders: cached()), .unknown(path: file))
    let manifest = "\(version)/.codex-plugin/plugin.json"
    XCTAssertEqual(check([manifest: text(#"{"mcpServers":["./.mcp.json"]}"#)], folders: cached()), .unknown(path: manifest))
    XCTAssertEqual(check([manifest: text("not json")], folders: cached()), .unknown(path: manifest))
  }

  /// ⟲ review-flagb SHOULD-1: a key written twice is unknown, in a manifest and in a server file.
  /// Foundation keeps the first value; Codex may take the last, or refuse the file.
  func testAKeyWrittenTwiceIsUnknown() {
    let manifest = "\(version)/.codex-plugin/plugin.json"
    XCTAssertEqual(
      check([manifest: text(#"{"mcpServers":"./none.json","mcpServers":{"commandos":\#(server)}}"#)], folders: cached()),
      .unknown(path: manifest))
    let file = "\(version)/.mcp.json"
    XCTAssertEqual(
      check([file: text(#"{"mcpServers":{"github":\#(server)},"mcpServers":{"commandos":\#(server)}}"#)], folders: cached()),
      .unknown(path: file))
  }

  /// ⟲ The real lookup over a scratch CODEX_HOME: a plugin cached as Codex 0.161.0 installs it, its
  /// server named `commandos` — found; renamed — none. The real folder lister follows a linked folder.
  func testTheRealLookupSeesACachedPluginsServer() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-plugins-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
    let plugin = root.appendingPathComponent("plugin-1.0.0", isDirectory: true)
    let probe = codexHome.appendingPathComponent("plugins/cache/local-mkt/probe", isDirectory: true)
    try FileManager.default.createDirectory(at: plugin.appendingPathComponent(".codex-plugin"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: probe.appendingPathComponent("1.0.0"), withDestinationURL: plugin)
    try Data(#"{"name":"probe","version":"1.0.0"}"#.utf8).write(to: plugin.appendingPathComponent(".codex-plugin/plugin.json"))
    let file = plugin.appendingPathComponent(".mcp.json")
    try Data(#"{"mcpServers":{"commandos":\#(server)}}"#.utf8).write(to: file)
    let lookups = AgentLaunchLookups.reading(helperPath: AutomationLaunchArgumentsTests.helperPath, defaultClaudeAccount: nil)

    XCTAssertEqual(lookups.codexServer(codexHome: codexHome.path, launchDirectory: root.path, waitingUpTo: 2), .defined)

    try Data(#"{"mcpServers":{"other":\#(server)}}"#.utf8).write(to: file)
    let other = root.appendingPathComponent("other", isDirectory: true).path
    XCTAssertEqual(lookups.codexServer(codexHome: codexHome.path, launchDirectory: other, waitingUpTo: 2), .none)
  }

  /// The real lister: subfolders only (a linked folder counts), missing is missing, a file is no folder.
  func testTheFolderListerListsFolders() throws {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-lister-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent("file.json"))
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("b"), withDestinationURL: root.appendingPathComponent("a"))
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("dangling"), withDestinationURL: root.appendingPathComponent("gone"))

    guard case .folders(let names) = CodexMCPServerCheck.listFolders(root.path) else { return XCTFail("not listed") }
    XCTAssertEqual(names.sorted(), ["a", "b"])
    XCTAssertEqual(CodexMCPServerCheck.listFolders(root.appendingPathComponent("missing").path), .missing)
    XCTAssertEqual(CodexMCPServerCheck.listFolders(root.appendingPathComponent("file.json").path), .missing)
  }

  /// A directory entry whose name is `bytes`, `length` long (all of them by default).
  private func entry(_ bytes: [UInt8], length: Int? = nil) -> UnsafeMutablePointer<dirent> {
    var entry = dirent()
    withUnsafeMutableBytes(of: &entry.d_name) { raw in
      for (index, byte) in bytes.enumerated() { raw[index] = byte }
    }
    entry.d_namlen = UInt16(length ?? bytes.count)
    let pointer = UnsafeMutablePointer<dirent>.allocate(capacity: 1)
    pointer.initialize(to: entry)
    return pointer
  }

  private func scratchFolder() throws -> URL {
    let root = URL(fileURLWithPath: "/private/tmp/commandos-readdir-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("a"), withIntermediateDirectories: true)
    return root
  }

  /// ⟲ review-flagb LOW-1: a read that fails partway (`readdir`'s nil with `errno` set) is no end of the
  /// listing: the folder is unreadable, never the folders read so far.
  func testAReadThatFailsPartwayIsUnreadable() throws {
    let root = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    var calls = 0
    let listed = CodexMCPServerCheck.listFolders(root.path) { folder in
      calls += 1
      guard calls == 1 else {
        errno = EIO
        return nil
      }
      return readdir(folder)
    }
    XCTAssertEqual(listed, .unreadable)
    XCTAssertEqual(CodexMCPServerCheck.listFolders(root.path), .folders(["a"]))
  }

  /// ⟲ review-flagb LOW-1: a name that isn't UTF-8 makes the folder unreadable: decoded with replacement
  /// characters it would name another file, which isn't there, so it would be skipped. A name is read
  /// to its length.
  func testANameThatIsNotUTF8IsUnreadable() throws {
    let root = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let bad = entry([0x61, 0xFF])
    defer { bad.deallocate() }
    var calls = 0
    let listed = CodexMCPServerCheck.listFolders(root.path) { _ in
      calls += 1
      return calls == 1 ? bad : nil
    }
    XCTAssertEqual(listed, .unreadable)
    XCTAssertNil(CodexMCPServerCheck.entryName(bad.pointee))
    let short = entry(Array("plugin".utf8), length: 3)
    defer { short.deallocate() }
    XCTAssertEqual(CodexMCPServerCheck.entryName(short.pointee), "plu")
  }
}
