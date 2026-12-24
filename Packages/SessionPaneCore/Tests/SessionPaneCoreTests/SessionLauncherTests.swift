import CommandOSShell
import Foundation
import XCTest

@testable import SessionPaneCore

final class SessionLauncherTests: XCTestCase {
  private func makeLauncher(
    base: [String: String] = ["PATH": "/usr/bin:/bin"],
    executableFiles: Set<String> = [],
    pathHits: [String: String] = [:],
    missingDirectories: Set<String> = []
  ) -> SessionLauncher {
    SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: base),
      pathResolver: { commandName, _ in pathHits[commandName] },
      isExecutableFile: { executableFiles.contains($0) },
      directoryExists: { !missingDirectories.contains($0) })
  }

  // MARK: resolveExecutable

  func testConfiguredExecutablePathIsUsedWhenUsable() throws {
    let launcher = makeLauncher(executableFiles: ["/opt/claude/claude"])
    let resolved = try launcher.resolveExecutable(
      commandName: "claude", configuredExecutablePath: "/opt/claude/claude",
      environment: ["PATH": "/usr/bin"])
    XCTAssertEqual(resolved, "/opt/claude/claude")
  }

  func testConfiguredExecutablePathFailsClosedWhenUnusable() {
    // A caller who configured a specific binary must get an honest error, never a silent PATH fallback.
    let launcher = makeLauncher(executableFiles: [], pathHits: ["claude": "/usr/bin/claude"])
    XCTAssertThrowsError(
      try launcher.resolveExecutable(
        commandName: "claude", configuredExecutablePath: "/opt/claude/claude",
        environment: ["PATH": "/usr/bin"])
    ) { error in
      XCTAssertEqual(
        error as? SessionLauncherError,
        .configuredExecutableUnusable("/opt/claude/claude"))
    }
  }

  func testFallsBackToPathSearchWhenNoConfiguredPath() throws {
    let launcher = makeLauncher(pathHits: ["codex": "/usr/local/bin/codex"])
    let resolved = try launcher.resolveExecutable(
      commandName: "codex", configuredExecutablePath: nil, environment: ["PATH": "/usr/local/bin"])
    XCTAssertEqual(resolved, "/usr/local/bin/codex")
  }

  func testThrowsWhenNotConfiguredAndNotOnPath() {
    let launcher = makeLauncher(pathHits: [:])
    XCTAssertThrowsError(
      try launcher.resolveExecutable(
        commandName: "ghost-cli", configuredExecutablePath: nil, environment: ["PATH": "/usr/bin"])
    ) { error in
      XCTAssertEqual(error as? SessionLauncherError, .executableNotFoundOnPath("ghost-cli"))
    }
  }

  // MARK: makeConfiguration — environment layering + working directory

  /// Themes (COLORFGBG): variables the app computes when each launch happens — a relaunch after a theme
  /// switch gets the new value — under the request's own overrides, which win.
  func testEnvironmentAtLaunchIsReadAtEachLaunchUnderTheRequestsOverrides() throws {
    let current = LockedValue(["COLORFGBG": "15;0"])
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: ["PATH": "/usr/bin"]),
      pathResolver: { _, _ in "/bin/zsh" }, isExecutableFile: { _ in true }, directoryExists: { _ in true },
      environmentAtLaunch: { current.value })
    let request = SessionLaunchRequest(commandName: "zsh", configuredExecutablePath: nil, projectDirectory: "/tmp")
    XCTAssertEqual(try launcher.makeConfiguration(for: request).environment["COLORFGBG"], "15;0")
    current.value = ["COLORFGBG": "0;15"]
    XCTAssertEqual(try launcher.makeConfiguration(for: request).environment["COLORFGBG"], "0;15")
    let overriding = SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: nil, projectDirectory: "/tmp",
      environmentOverrides: ["COLORFGBG": "7;0"])
    XCTAssertEqual(try launcher.makeConfiguration(for: overriding).environment["COLORFGBG"], "7;0")
  }

  func testMakeConfigurationLayersOverridesOverBaseEnvironment() throws {
    let launcher = makeLauncher(
      base: ["PATH": "/usr/bin", "HOME": "/private/tmp/fixture-home"],
      pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(
      commandName: "claude", projectDirectory: "/private/tmp/fixture-home/projects/widget",
      environmentOverrides: ["CLAUDE_CONFIG_DIR": "/private/tmp/fixture-home/.claude-work"])
    let configuration = try launcher.makeConfiguration(for: request)
    XCTAssertEqual(configuration.environment["CLAUDE_CONFIG_DIR"], "/private/tmp/fixture-home/.claude-work")
    // The base HOME must survive untouched — overrides layer, they do not replace the whole base.
    XCTAssertEqual(configuration.environment["HOME"], "/private/tmp/fixture-home")
  }

  func testMakeConfigurationOverrideWinsOverBaseOnKeyCollision() throws {
    let launcher = makeLauncher(
      base: ["PATH": "/usr/bin", "CLAUDE_CONFIG_DIR": "/private/tmp/fixture-home/.claude"],
      pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(
      commandName: "claude", projectDirectory: "/private/tmp/project",
      environmentOverrides: ["CLAUDE_CONFIG_DIR": "/private/tmp/fixture-home/.claude-work"])
    let configuration = try launcher.makeConfiguration(for: request)
    XCTAssertEqual(configuration.environment["CLAUDE_CONFIG_DIR"], "/private/tmp/fixture-home/.claude-work")
  }

  /// §S1.5: an ambient GIT_DIR in the app's environment must not reach an agent — it would redirect
  /// every git command the agent runs away from its launch folder.
  func testMakeConfigurationDropsRemovedPrefixesFromBaseAndOverrides() throws {
    let launcher = makeLauncher(
      base: ["PATH": "/usr/bin", "GIT_DIR": "/private/tmp/other/.git", "GIT_WORK_TREE": "/private/tmp/other"],
      pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(
      commandName: "claude", projectDirectory: "/private/tmp/project",
      environmentOverrides: ["GIT_INDEX_FILE": "/private/tmp/other/.git/index", "PWD": "/private/tmp/project"],
      removedEnvironmentPrefixes: ["GIT_"])
    let environment = try launcher.makeConfiguration(for: request).environment
    XCTAssertFalse(environment.keys.contains { $0.hasPrefix("GIT_") }, "\(environment.keys.sorted())")
    XCTAssertEqual(environment["PATH"], "/usr/bin")
    XCTAssertEqual(environment["PWD"], "/private/tmp/project")
  }

  /// ⟲ A protected override is set after the removal: an agent drops every inherited `CLAUDE_CODE_*`
  /// and still gets CommandOS's own `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1` (core-three §3.6). A plain
  /// override with a removed prefix stays dropped.
  func testAProtectedOverrideSurvivesTheRemovalOfItsPrefix() throws {
    let launcher = makeLauncher(
      base: ["PATH": "/usr/bin", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY": "0"],
      pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(
      commandName: "claude", projectDirectory: "/private/tmp/project",
      environmentOverrides: ["CLAUDE_CODE_SSE_PORT": "1"], removedEnvironmentPrefixes: ["CLAUDE_CODE_"],
      protectedEnvironmentOverrides: ["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY": "1"])
    let environment = try launcher.makeConfiguration(for: request).environment
    XCTAssertEqual(environment.keys.filter { $0.hasPrefix("CLAUDE_CODE_") }, ["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"])
    XCTAssertEqual(environment["CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"], "1")
  }

  func testMakeConfigurationKeepsEverythingWhenNothingIsRemoved() throws {
    let launcher = makeLauncher(base: ["PATH": "/usr/bin", "GIT_DIR": "/private/tmp/other/.git"], pathHits: ["zsh": "/bin/zsh"])
    let request = SessionLaunchRequest(commandName: "zsh", projectDirectory: "/private/tmp/project")
    XCTAssertEqual(try launcher.makeConfiguration(for: request).environment["GIT_DIR"], "/private/tmp/other/.git")
  }

  func testMakeConfigurationSetsProjectDirectoryAsWorkingDirectory() throws {
    let launcher = makeLauncher(pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(commandName: "claude", projectDirectory: "/tmp/some-project")
    let configuration = try launcher.makeConfiguration(for: request)
    XCTAssertEqual(configuration.workingDirectory, "/tmp/some-project")
    XCTAssertEqual(configuration.harnessPath, "/usr/bin/claude")
  }

  func testMakeConfigurationPassesArguments() throws {
    let launcher = makeLauncher(pathHits: ["claude": "/usr/bin/claude"])
    let request = SessionLaunchRequest(
      commandName: "claude", arguments: ["--resume", "abc"], projectDirectory: "/tmp/project")
    let configuration = try launcher.makeConfiguration(for: request)
    XCTAssertEqual(configuration.arguments, ["--resume", "abc"])
  }

  /// Shells and agents get the line discipline every real terminal starts with (OPOST/ONLCR on), so a
  /// newline returns to column 0. Raw is only for TerminalCore's byte-fidelity battery.
  func testMakeConfigurationUsesTheCookedLineDisciplineOfARealTerminal() throws {
    let launcher = makeLauncher(pathHits: ["zsh": "/bin/zsh"])
    let configuration = try launcher.makeConfiguration(
      for: SessionLaunchRequest(commandName: "zsh", projectDirectory: NSTemporaryDirectory()))
    XCTAssertEqual(configuration.lineDiscipline, .defaultCooked)
  }

  func testMakeConfigurationFailsWhenProjectDirectoryIsMissing() {
    // A deleted project folder must fail visibly before spawning — the child would otherwise exit 126
    // with nothing on screen.
    let launcher = makeLauncher(
      pathHits: ["claude": "/usr/bin/claude"], missingDirectories: ["/private/tmp/deleted-project"])
    let request = SessionLaunchRequest(commandName: "claude", projectDirectory: "/private/tmp/deleted-project")
    XCTAssertThrowsError(try launcher.makeConfiguration(for: request)) { error in
      XCTAssertEqual(error as? SessionLauncherError, .projectDirectoryMissing("/private/tmp/deleted-project"))
    }
  }

  func testDefaultDirectoryCheckSeesRealFolders() {
    XCTAssertTrue(SessionLauncher.isDirectory(NSTemporaryDirectory()))
    XCTAssertFalse(SessionLauncher.isDirectory("/bin/cat"))
    XCTAssertFalse(SessionLauncher.isDirectory("/private/tmp/no-such-folder-\(UUID().uuidString)"))
  }

  // MARK: default PATH search (production seam, no injected fake)

  func testDefaultSearchPathFindsRealExecutableOnRealPath() {
    // /bin/cat exists on every macOS host — this proves the PRODUCTION resolver (not the test fake)
    // actually walks PATH and checks executability, not just the injected seam.
    let resolved = SessionLauncher.searchPath(commandName: "cat", environment: ["PATH": "/usr/bin:/bin"])
    XCTAssertEqual(resolved, "/bin/cat")
  }

  func testDefaultSearchPathReturnsNilWhenPathUnset() {
    XCTAssertNil(SessionLauncher.searchPath(commandName: "cat", environment: [:]))
  }

  // MARK: Q22 — a folder is never a program (real files in a temporary folder)

  /// An empty Command field once found `"<PATH entry>/"`, the folder itself, and launched a dead
  /// session ("Exited (code 127)"). A blank name is refused before any lookup: `bin/` holds a real
  /// executable named two spaces, which only the name check keeps out.
  func testSearchPathRefusesEmptyAndBlankNames() throws {
    let folders = try FixtureFolders()
    try folders.makeExecutable("bin/  ")
    let path = ["PATH": folders.path("bin")]
    XCTAssertNil(SessionLauncher.searchPath(commandName: "", environment: path))
    XCTAssertNil(SessionLauncher.searchPath(commandName: "  ", environment: path))
  }

  /// A folder's search bit passes `isExecutableFile`; the search skips it and goes on down PATH.
  func testSearchPathSkipsAFolderNamedLikeTheCommand() throws {
    let folders = try FixtureFolders()
    try folders.makeFolder("first/tool")
    try folders.makeExecutable("second/tool")
    let resolved = SessionLauncher.searchPath(
      commandName: "tool", environment: ["PATH": "\(folders.path("first")):\(folders.path("second"))"])
    XCTAssertEqual(resolved, folders.path("second/tool"))
    XCTAssertNil(SessionLauncher.searchPath(commandName: "tool", environment: ["PATH": folders.path("first")]))
  }

  /// The folder check follows symlinks (A7): a link to a folder is a folder.
  func testSearchPathSkipsASymlinkToAFolder() throws {
    let folders = try FixtureFolders()
    try folders.makeFolder("elsewhere/tool-folder")
    try folders.makeLink("first/tool", to: "elsewhere/tool-folder")
    XCTAssertNil(SessionLauncher.searchPath(commandName: "tool", environment: ["PATH": folders.path("first")]))
  }

  /// nvm's `claude` is a symlink to the real program: it still resolves, at the link's own path (A7).
  func testSearchPathResolvesASymlinkToAnExecutable() throws {
    let folders = try FixtureFolders()
    try folders.makeExecutable("lib/claude-real")
    try folders.makeLink("bin/claude", to: "lib/claude-real")
    XCTAssertEqual(
      SessionLauncher.searchPath(commandName: "claude", environment: ["PATH": folders.path("bin")]),
      folders.path("bin/claude"))
  }

  /// A configured path that is a folder fails closed, like any other unusable path (A7). Default
  /// seams: this is the production check.
  func testAConfiguredFolderIsRefused() throws {
    let folders = try FixtureFolders()
    try folders.makeFolder("claude")
    let launcher = SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: ["PATH": "/usr/bin:/bin"]))
    XCTAssertThrowsError(
      try launcher.resolveExecutable(
        commandName: "claude", configuredExecutablePath: folders.path("claude"), environment: [:])
    ) { error in
      XCTAssertEqual(error as? SessionLauncherError, .configuredExecutableUnusable(folders.path("claude")))
    }
  }

  func testAConfiguredSymlinkToAnExecutableIsUsed() throws {
    let folders = try FixtureFolders()
    try folders.makeExecutable("lib/claude-real")
    try folders.makeLink("bin/claude", to: "lib/claude-real")
    let launcher = SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: ["PATH": "/usr/bin:/bin"]))
    XCTAssertEqual(
      try launcher.resolveExecutable(
        commandName: "claude", configuredExecutablePath: folders.path("bin/claude"), environment: [:]),
      folders.path("bin/claude"))
  }

  func testIsExecutableProgram() throws {
    let folders = try FixtureFolders()
    try folders.makeExecutable("bin/tool")
    try folders.makeFolder("bin/folder")
    XCTAssertTrue(SessionLauncher.isExecutableProgram(folders.path("bin/tool")))
    XCTAssertFalse(SessionLauncher.isExecutableProgram(folders.path("bin/folder")))
    XCTAssertFalse(SessionLauncher.isExecutableProgram(folders.path("bin/missing")))
  }
}

/// A temporary folder of real files, links and folders, removed when the test's value goes away.
private final class FixtureFolders {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: root)
  }

  func path(_ relative: String) -> String {
    root.appendingPathComponent(relative).path
  }

  func makeFolder(_ relative: String) throws {
    try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
  }

  func makeExecutable(_ relative: String) throws {
    let file = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
  }

  func makeLink(_ relative: String, to target: String) throws {
    let link = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: path(target))
  }
}

/// A value a test changes between launches, read from the launcher's `@Sendable` closure.
private final class LockedValue<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) { stored = value }

  var value: Value {
    get {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }
    set {
      lock.lock()
      stored = newValue
      lock.unlock()
    }
  }
}
