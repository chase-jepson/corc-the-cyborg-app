import XCTest
import CommandOSShell
import SessionAllocation
import SessionPaneCore
@testable import OrchestrationCore

/// WS-E live-launch resolver: subscription + model + project directory -> `SessionLaunchRequest`. Pure
/// — no process spawning, no filesystem access. Fixture toolchain mirrors this machine's real facts
/// (paths only, never touched on disk here) so the mapping asserted is the one that actually matters.
/// The account model is uniform across BOTH providers: Provider x Workspace = 4 subscriptions, each
/// with its own config-dir path (command-orc correction 2026-09-08 — codex has two accounts, not one).
final class AgentLaunchResolverTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [
      .personal: "/private/tmp/fixtures/claude-personal",
      .work: "/private/tmp/fixtures/claude-work",
    ],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [
      .personal: "/private/tmp/fixtures/codex-home-personal",
      .work: "/private/tmp/fixtures/codex-home-work",
    ])

  // MARK: Agent environment (S1.5 / §3b S3)

  func testEveryAgentDropsGitVariables() throws {
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      let request = try resolver.resolve(
        subscription: subscription, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
      XCTAssertTrue(request.removedEnvironmentPrefixes.contains("GIT_"), "\(subscription)")
    }
  }

  /// Live QA 2026-09-27: an app started from a Claude Code session (in VS Code) handed its agents the
  /// host session's markers — CLAUDECODE, its messaging socket + token, VS Code's git askpass, the
  /// Codex companion ids. An agent must start as a fresh top-level session, not a child of the host.
  func testAgentTerminalConfigurationDropsHostAgentMarkers() throws {
    let kept = [
      "PATH": "/usr/bin", "HOME": "/private/tmp/fixture-home", "LANG": "en_US.UTF-8",
      "SSH_AUTH_SOCK": "/private/tmp/agent.sock", "TERM": "xterm-256color", "SHELL": "/bin/zsh",
      "USER": "fixture", "TMPDIR": "/private/tmp/",
    ]
    let hostMarkers = [
      "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SESSION_ID": "s",
      "CLAUDE_CODE_MESSAGING_SOCKET": "/private/tmp/cc.sock", "CLAUDE_CODE_MESSAGING_TOKEN": "t",
      "CLAUDE_CODE_SSE_PORT": "1", "CLAUDE_EFFORT": "medium", "CLAUDE_PID": "1",
      "CLAUDE_PLUGIN_DATA": "/private/tmp/plugin", "AI_AGENT": "claude-code",
      "VSCODE_GIT_IPC_HANDLE": "/private/tmp/vscode.sock", "VSCODE_INJECTION": "1",
      "CODEX_COMPANION_SESSION_ID": "c", "CODEX_COMPANION_TRANSCRIPT_PATH": "/private/tmp/t.jsonl",
      "CODEX_SANDBOX": "seatbelt", "CODEX_SANDBOX_NETWORK_DISABLED": "1", "CODEX_THREAD_ID": "x",
      "TERM_PROGRAM": "vscode", "TERM_PROGRAM_VERSION": "1.0", "NoDefaultCurrentDirectoryInExePath": "1",
    ]
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: kept.merging(hostMarkers) { base, _ in base }),
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    for subscription in [Subscription.claudePersonal, .claudeWork, .codexPersonal, .codexWork] {
      let environment = try launcher.makeConfiguration(
        for: resolver.resolve(
          subscription: subscription, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
      ).environment
      for marker in hostMarkers.keys {
        XCTAssertNil(environment[marker], "\(subscription) kept \(marker)")
      }
      for (name, value) in kept {
        XCTAssertEqual(environment[name], value, "\(subscription) lost \(name)")
      }
    }
  }

  /// The config-home variables the resolver sets must survive the marker strip.
  func testHostMarkerStripKeepsTheAccountConfigHomes() throws {
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: ["PATH": "/usr/bin", "CLAUDECODE": "1"]),
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let claude = try launcher.makeConfiguration(
      for: resolver.resolve(
        subscription: .claudeWork, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)).environment
    let codex = try launcher.makeConfiguration(
      for: resolver.resolve(
        subscription: .codexWork, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)).environment
    XCTAssertEqual(claude["CLAUDE_CONFIG_DIR"], "/private/tmp/fixtures/claude-work")
    XCTAssertEqual(codex["CODEX_HOME"], "/private/tmp/fixtures/codex-home-work")
  }

  /// Review M2: only an Own-copy launch sets PWD (its folder is already canonical). A Your-folder
  /// launch keeps the inherited PWD exactly as before, so Claude finds its transcripts where it
  /// stored them.
  func testOnlyAnOwnCopyLaunchSetsPWD() throws {
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    for subscription in [Subscription.claudePersonal, .codexPersonal] {
      let yourFolder = try resolver.resolve(
        subscription: subscription, model: "m", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
      XCTAssertNil(yourFolder.environmentOverrides["PWD"], "\(subscription)")
      let ownCopy = try resolver.resolve(
        subscription: subscription, model: "m", projectDirectory: "/private/tmp/repo.worktrees/fix/apps/web",
        setsWorkingDirectory: true, banners: .untouched, automation: nil)
      XCTAssertEqual(ownCopy.environmentOverrides["PWD"], "/private/tmp/repo.worktrees/fix/apps/web", "\(subscription)")
    }
  }

  /// End to end through the real launcher: an agent's terminal never inherits the app's GIT_DIR;
  /// PWD is the inherited one in your folder and the copy's folder in an Own copy.
  func testAgentTerminalConfigurationHasNoGitVariablesFromTheAppEnvironment() throws {
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: [
        "PATH": "/usr/bin", "GIT_DIR": "/private/tmp/other/.git", "GIT_WORK_TREE": "/private/tmp/other",
        "PWD": "/private/tmp/app-cwd",
      ]),
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    let resolver = AgentLaunchResolver(toolchain: toolchain)
    let yourFolder = try launcher.makeConfiguration(
      for: resolver.resolve(
        subscription: .claudePersonal, model: "haiku", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    ).environment
    let ownCopy = try launcher.makeConfiguration(
      for: resolver.resolve(
        subscription: .claudePersonal, model: "haiku", projectDirectory: "/private/tmp/repo.worktrees/fix",
        setsWorkingDirectory: true, banners: .untouched, automation: nil)
    ).environment
    for environment in [yourFolder, ownCopy] {
      XCTAssertNil(environment["GIT_DIR"])
      XCTAssertNil(environment["GIT_WORK_TREE"])
    }
    XCTAssertEqual(yourFolder["PWD"], "/private/tmp/app-cwd")
    XCTAssertEqual(ownCopy["PWD"], "/private/tmp/repo.worktrees/fix")
  }

  // MARK: Claude — provider identity, model flag, per-workspace config dir

  func testClaudePersonalMapsPersonalConfigDirAndModelFlag() throws {
    let request = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .claudePersonal, model: "haiku", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertEqual(request.commandName, "claude")
    XCTAssertEqual(request.configuredExecutablePath, "/private/tmp/fixtures/claude")
    XCTAssertEqual(request.arguments, ["--model", "haiku", "--settings", #"{"env":{"CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN":"0","CLAUDE_CODE_NO_FLICKER":"1"},"theme":"auto"}"#])
    XCTAssertEqual(request.projectDirectory, "/tmp/project")
    XCTAssertEqual(
      request.environmentOverrides, ["CLAUDE_CONFIG_DIR": "/private/tmp/fixtures/claude-personal"])
  }

  func testClaudeWorkMapsWorkConfigDir() throws {
    let request = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .claudeWork, model: "sonnet", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertEqual(
      request.environmentOverrides, ["CLAUDE_CONFIG_DIR": "/private/tmp/fixtures/claude-work"])
  }

  /// AP-10-style guard: personal and work are FOUR-DISTINCT-identity territory — this is the exact
  /// mutation-check target (swap the mapping and this must go red).
  func testClaudePersonalAndWorkResolveToDistinctConfigDirs() throws {
    let personal = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .claudePersonal, model: "haiku", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    let work = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .claudeWork, model: "haiku", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertNotEqual(personal.environmentOverrides, work.environmentOverrides)
    XCTAssertEqual(
      personal.environmentOverrides["CLAUDE_CONFIG_DIR"], "/private/tmp/fixtures/claude-personal")
    XCTAssertEqual(work.environmentOverrides["CLAUDE_CONFIG_DIR"], "/private/tmp/fixtures/claude-work")
  }

  // MARK: Claude — the default config home launches with NO CLAUDE_CONFIG_DIR (live QA 2026-09-27)

  /// Setting CLAUDE_CONFIG_DIR, even to the default `~/.claude`, makes Claude read a hashed Keychain
  /// entry and `<dir>/.claude.json` instead of the default ones — a logged-in Mac reads as logged out.
  private func toolchainWithDefault(_ defaultDir: String) -> AgentToolchain {
    AgentToolchain(
      claudeExecutablePath: "/private/tmp/fixtures/claude",
      claudeConfigDirByWorkspace: [
        .personal: "/private/tmp/fixtures/claude-personal",
        .work: "/private/tmp/fixtures/claude-work",
      ],
      claudeDefaultConfigDir: defaultDir,
      codexExecutablePath: "/private/tmp/fixtures/codex",
      codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])
  }

  func testClaudeOnTheDefaultConfigHomeSetsNoConfigDirAndDropsAnInheritedOne() throws {
    let request = try AgentLaunchResolver(toolchain: toolchainWithDefault("/private/tmp/fixtures/claude-personal"))
      .resolve(
        subscription: .claudePersonal, model: "haiku", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    XCTAssertNil(request.environmentOverrides["CLAUDE_CONFIG_DIR"])
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: [
        "PATH": "/usr/bin", "HOME": "/private/tmp/fixture-home", "CLAUDE_CONFIG_DIR": "/private/tmp/elsewhere",
      ]),
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    let environment = try launcher.makeConfiguration(for: request).environment
    XCTAssertNil(environment["CLAUDE_CONFIG_DIR"])
    XCTAssertEqual(environment["HOME"], "/private/tmp/fixture-home")
  }

  /// The comparison is on the canonical path: a trailing slash or a `.`/`..` step is the same folder.
  func testDefaultConfigHomeMatchIgnoresPathSpelling() throws {
    for spelling in [
      "/private/tmp/fixtures/claude-personal/", "/private/tmp/fixtures/./claude-personal",
      "/private/tmp/fixtures/x/../claude-personal", "/private/tmp//fixtures/claude-personal",
    ] {
      let request = try AgentLaunchResolver(toolchain: toolchainWithDefault(spelling))
        .resolve(
          subscription: .claudePersonal, model: "haiku", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
      XCTAssertNil(request.environmentOverrides["CLAUDE_CONFIG_DIR"], spelling)
    }
  }

  /// A non-default home (e.g. ~/.claude-work) still sets CLAUDE_CONFIG_DIR, over any inherited one.
  func testClaudeOnANonDefaultConfigHomeStillSetsIt() throws {
    let request = try AgentLaunchResolver(toolchain: toolchainWithDefault("/private/tmp/fixtures/claude-personal"))
      .resolve(subscription: .claudeWork, model: "haiku", projectDirectory: "/private/tmp/repo", banners: .untouched, automation: nil)
    XCTAssertEqual(request.environmentOverrides["CLAUDE_CONFIG_DIR"], "/private/tmp/fixtures/claude-work")
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: [
        "PATH": "/usr/bin", "CLAUDE_CONFIG_DIR": "/private/tmp/elsewhere",
      ]),
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    XCTAssertEqual(
      try launcher.makeConfiguration(for: request).environment["CLAUDE_CONFIG_DIR"],
      "/private/tmp/fixtures/claude-work")
  }

  // MARK: Codex — provider identity, model flag, per-workspace CODEX_HOME (two accounts, mirrors claude)

  func testCodexPersonalMapsPersonalHomeAndModelFlag() throws {
    let request = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexPersonal, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertEqual(request.commandName, "codex")
    XCTAssertEqual(request.configuredExecutablePath, "/private/tmp/fixtures/codex")
    XCTAssertEqual(request.arguments, ["-m", "luna", "-c", "check_for_update_on_startup=false"])
    XCTAssertEqual(
      request.environmentOverrides, ["CODEX_HOME": "/private/tmp/fixtures/codex-home-personal"])
  }

  func testCodexWorkMapsWorkHome() throws {
    let request = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexWork, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertEqual(
      request.environmentOverrides, ["CODEX_HOME": "/private/tmp/fixtures/codex-home-work"])
  }

  /// Same AP-10-style guard as claude — this is the codex half of the mutation-check target.
  func testCodexPersonalAndWorkResolveToDistinctHomes() throws {
    let personal = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexPersonal, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    let work = try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexWork, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    XCTAssertNotEqual(personal.environmentOverrides, work.environmentOverrides)
    XCTAssertEqual(
      personal.environmentOverrides["CODEX_HOME"], "/private/tmp/fixtures/codex-home-personal")
    XCTAssertEqual(work.environmentOverrides["CODEX_HOME"], "/private/tmp/fixtures/codex-home-work")
  }

  // MARK: Fail-closed

  func testThrowsOnUnsupportedClaudeWorkspaceMissingFromToolchain() {
    let sparse = AgentToolchain(
      claudeExecutablePath: "/path/claude", claudeConfigDirByWorkspace: [.personal: "/dir"],
      codexExecutablePath: "/path/codex", codexHomeByWorkspace: [.personal: "/codex-dir"])
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: sparse).resolve(
        subscription: .claudeWork, model: "haiku", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .unsupportedSubscription(.claudeWork))
    }
  }

  func testThrowsOnUnsupportedCodexWorkspaceMissingFromToolchain() {
    let sparse = AgentToolchain(
      claudeExecutablePath: "/path/claude", claudeConfigDirByWorkspace: [.personal: "/dir"],
      codexExecutablePath: "/path/codex", codexHomeByWorkspace: [.personal: "/codex-dir"])
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: sparse).resolve(
        subscription: .codexWork, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .unsupportedSubscription(.codexWork))
    }
  }

  func testThrowsOnMissingClaudeExecutablePath() {
    let noExecutable = AgentToolchain(
      claudeExecutablePath: "", claudeConfigDirByWorkspace: [.personal: "/dir"],
      codexExecutablePath: "/path/codex", codexHomeByWorkspace: [.personal: "/codex-dir"])
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: noExecutable).resolve(
        subscription: .claudePersonal, model: "haiku", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .missingExecutablePath(.claude))
    }
  }

  func testThrowsOnMissingCodexExecutablePath() {
    let noExecutable = AgentToolchain(
      claudeExecutablePath: "/path/claude", claudeConfigDirByWorkspace: [.personal: "/dir"],
      codexExecutablePath: "", codexHomeByWorkspace: [.personal: "/codex-dir"])
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: noExecutable).resolve(
        subscription: .codexPersonal, model: "luna", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .missingExecutablePath(.codex))
    }
  }

  func testThrowsOnEmptyModel() {
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: toolchain).resolve(
        subscription: .claudePersonal, model: "   ", projectDirectory: "/tmp/project", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .emptyModel)
    }
  }

  func testThrowsOnEmptyProjectDirectory() {
    XCTAssertThrowsError(
      try AgentLaunchResolver(toolchain: toolchain).resolve(
        subscription: .claudePersonal, model: "haiku", projectDirectory: "", banners: .untouched, automation: nil)
    ) { error in
      XCTAssertEqual(error as? AgentLaunchError, .emptyProjectDirectory)
    }
  }
}
