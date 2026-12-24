import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// CX0 review MED-1 and LOW-6, on a fake account home under /private/tmp. MED-1: with a launch folder under the owner's
/// home, the walk up reaches `<home>/.codex`, the owner's real Codex home, not a project's layer: a Debug test-home run
/// reads nothing there. A project's own `.codex` still counts. LOW-6: every pane of such a run has the test home.
final class CodexLayerSkipTests: XCTestCase {
  private var root: URL!
  private var accountHome: String { root.appendingPathComponent("account").path }
  private var realCodexHome: String { accountHome + "/.codex" }
  private var project: String { accountHome + "/Projects/repo" }
  private let defines = Data("[mcp_servers.commandos]\ncommand = \"theirs\"\n".utf8)

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/cx0-layers-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: realCodexHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  /// The check over fake files, and the paths it read.
  private func check(
    _ files: [String: Data], skip: CodexLayerSkip
  ) -> (finding: ClaudeMCPServerCheck.Finding, read: [String]) {
    var reads: [String] = []
    let finding = CodexMCPServerCheck.check(
      serverName: "commandos", codexHome: "/private/tmp/cx0-fixture/test-home", launchDirectory: project,
      realPath: { $0 },
      read: { path in
        reads.append(path)
        return files[path].map { .contents($0) } ?? .missing
      },
      hasManagedPreferences: { false }, isPresent: { _ in false }, listFolders: { _ in .missing }, layerSkip: skip)
    return (finding, reads)
  }

  /// ⟲ Without a skip the walk reads `<home>/.codex/config.toml` as a layer, as a normal run does: Codex loads it.
  func testANormalRunStillReadsTheLayerAboveTheLaunchFolder() {
    let config = realCodexHome + "/config.toml"
    let answer = check([config: defines], skip: .none)
    XCTAssertEqual(answer.finding, .defined(path: config))
  }

  /// ⟲ A test-home run never reads the owner's config on the way up: not "not defined" by luck, not read at all.
  func testATestHomeRunNeverReadsARealHomesConfig() {
    let config = realCodexHome + "/config.toml"
    let answer = check([config: defines], skip: CodexLayerSkip(realHomes: [realCodexHome]))
    XCTAssertEqual(answer.finding, .none)
    XCTAssertFalse(answer.read.contains(config), "it read the owner's config")
  }

  /// ⟲ The real home is told by device and inode, through a link: a link to it counts, whatever its spelling.
  func testTheRealHomeIsToldByIdentity() throws {
    let link = root.appendingPathComponent("a-link-to-the-real-home").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: realCodexHome)
    XCTAssertTrue(CodexLayerSkip(realHomes: [link]).skips(folder: accountHome))
    XCTAssertTrue(CodexLayerSkip(realHomes: [realCodexHome]).skips(folder: accountHome))
    XCTAssertFalse(CodexLayerSkip(realHomes: [realCodexHome]).skips(folder: project), "no .codex there")
    XCTAssertFalse(CodexLayerSkip.none.skips(folder: accountHome))
    XCTAssertFalse(CodexLayerSkip(realHomes: [root.appendingPathComponent("none").path]).skips(folder: accountHome))
  }

  /// ⟲ A project's own `.codex` still counts in a test-home run: only a real home is skipped.
  func testAProjectsOwnLayerStillCounts() throws {
    try FileManager.default.createDirectory(atPath: project + "/.codex", withIntermediateDirectories: true)
    let config = project + "/.codex/config.toml"
    XCTAssertEqual(
      check([config: defines], skip: CodexLayerSkip(realHomes: [realCodexHome])).finding, .defined(path: config))
  }

  /// ⟲ The unload-delay reader skips it too, on its walk to `/` (a config names `project_root_markers`) and when the
  /// launch folder IS the owner's home.
  func testTheUnloadDelayReaderSkipsARealHome() {
    let config = realCodexHome + "/config.toml"
    let read: (String) -> Data? = { $0 == config ? Data("thread_unload_delay_secs = 1\n".utf8) : nil }
    let walk = { (skip: CodexLayerSkip, folder: String, markers: Bool) in
      CodexThreadUnloadDelay.projectSeconds(
        folder: folder, namesRootMarkers: markers, read: read, holdsMarker: { _ in false }, layerSkip: skip)
    }
    let skip = CodexLayerSkip(realHomes: [realCodexHome])
    XCTAssertEqual(walk(.none, project, true), 1, "a normal run reads it")
    XCTAssertEqual(walk(skip, project, true), CodexThreadUnloadDelay.defaultSeconds)
    XCTAssertEqual(walk(.none, accountHome, false), 1)
    XCTAssertEqual(walk(skip, accountHome, false), CodexThreadUnloadDelay.defaultSeconds)
  }

  /// ⟲ (LOW-6) With the launch environment pinned, a Claude pane and a shell pane have the test home too: a `codex`
  /// started in either uses it.
  func testEveryPaneHasTheTestHome() throws {
    let testHome = "/private/tmp/cx0-fixture/test-home"
    let base = ["PATH": "/usr/bin", "CODEX_HOME": "/elsewhere"]
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: base, pinned: ["CODEX_HOME": testHome]),
      pathResolver: { name, _ in "/private/tmp/cx0-fixture/\(name)" }, isExecutableFile: { _ in true },
      directoryExists: { _ in true })
    let toolchain = AgentToolchain(
      claudeExecutablePath: "/private/tmp/cx0-fixture/claude",
      claudeConfigDirByWorkspace: [.personal: "/private/tmp/cx0-fixture/claude-personal"],
      codexExecutablePath: "/private/tmp/cx0-fixture/codex", codexHomeByWorkspace: [:], codexTestHome: testHome)
    let claude = try launcher.makeConfiguration(
      for: AgentLaunchResolver(toolchain: toolchain).resolve(
        subscription: .claudePersonal, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched,
        automation: nil))
    XCTAssertEqual(claude.environment["CODEX_HOME"], testHome)
    let shell = try launcher.makeConfiguration(
      for: SessionLaunchRequest.shell(
        commandName: "zsh", projectDirectory: "/private/tmp/repo", baseEnvironment: base))
    XCTAssertEqual(shell.environment["CODEX_HOME"], testHome)
  }
}
