import Foundation
import XCTest

/// CX0, A9 (Codex automation plan 2026-11-01): a Debug run's `--corc-codex-home <folder>` maps the personal Codex
/// account to that folder and drops the work account, and EVERY Codex child the app starts gets it as `CODEX_HOME`.
/// The App has no test target, so these pin its source text: the flag is read in Debug only, the candidate dict is
/// replaced (not only `current`), each Codex child site takes its home from the one toolchain, every child's environment
/// has the home too, and each child's start re-checks it. The census lists every place in the App and the packages
/// that starts a child process, how many starts each has, and how its Codex children get their home or why it runs
/// none: a new site, or a new start in a listed file, fails here until it is listed. The behavior is OrchestrationCore's
/// (`AgentToolchainCodexTestHomeTests`, `CodexTestHomeFlagTests`) and this package's (`ChildStartCheckTests`,
/// `ProcessLaunchEnvironmentPinnedTests`). Comments are removed first.
final class CodexTestHomeSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let configuration = "App/Sources/Orchestration/AgentToolchainConfiguration.swift"
  private static let planner = "App/Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift"
  private static let launcher = "App/Sources/Orchestration/AgentLauncher.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
  }

  /// Every Swift file under `folder` (from the repository root), with its code.
  private static func sources(in folder: String) throws -> [(path: String, code: String)] {
    let url = root.appendingPathComponent(folder)
    let files = try XCTUnwrap(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
    return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { file in
      let path = String(file.path.dropFirst(root.path.count + 1))
      return (path, try code(path))
    }.sorted { $0.path < $1.path }
  }

  /// The App's sources and every package's `Sources` (never its tests, never `.build`).
  private static func allSources() throws -> [(path: String, code: String)] {
    let packages = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Packages").path)
      .filter { FileManager.default.fileExists(atPath: root.appendingPathComponent("Packages/\($0)/Sources").path) }
      .sorted()
    return try Self.sources(in: "App/Sources") + packages.flatMap { try Self.sources(in: "Packages/\($0)/Sources") }
  }

  private static func count(_ needle: String, in code: String) -> Int {
    code.components(separatedBy: needle).count - 1
  }

  // MARK: The flag and the candidate dict

  /// ⟲ The flag is read in Debug only, once, and a bad one stops the launch; a Release build's test home is nil. No
  /// other App file names the flag's type.
  func testTheTestHomeIsReadInDebugOnly() throws {
    let configuration = try Self.code(Self.configuration)
    let release = DebugPtyTapSourceTests.releaseCode(configuration)
    XCTAssertTrue(release.contains("static let codexTestHome: String? = nil"), "Release has no test home")
    XCTAssertFalse(release.contains("CodexTestHomeFlag"), "Release reads the flag")
    XCTAssertTrue(release.contains("private static let everyRealCodexHome: [String] = []"))
    XCTAssertTrue(
      configuration.contains(
        "switch CodexTestHomeFlag.home(in: ProcessInfo.processInfo.arguments, realHomes: everyRealCodexHome) {"))
    XCTAssertTrue(configuration.contains("case .failure(let problem): AppModel.stopLaunch(problem.description)"))
    XCTAssertTrue(
      configuration.contains(
        "private static let everyRealCodexHome = CodexTestHomeFlag.withAccountHome(Array(realCodexHomes.values))"),
      "the real homes, also under the account database's home")
    let app = try Self.sources(in: "App/Sources")
    XCTAssertEqual(app.filter { $0.code.contains("CodexTestHomeFlag") }.map(\.path), [Self.configuration])
  }

  /// ⟲ (LOW-7, d1 MED-2, L8) A Debug run with a test home re-checks it before each child, and refuses a Codex child whose
  /// project walk reaches a real home: the App installs the check in `AppModel.init` before the launch environment
  /// exists, a changed home stops the run, a refusal is thrown to the spawn point, and the home goes into this process's
  /// own environment first. Each spawn point runs the check, in Debug only, and starts no child on a refusal. The check's
  /// file is Debug only from its first line to its last.
  func testEachChildStartIsCheckedInDebugOnly() throws {
    let configuration = try Self.code(Self.configuration)
    let install = try XCTUnwrap(configuration.range(of: "static func installCodexTestHomeCheck() {"))
    let rest = String(configuration[install.lowerBound...])
    XCTAssertTrue(rest.contains("guard let identity = CodexTestHomeFlag.identity(of: codexTestHome) else {"))
    let set = try XCTUnwrap(rest.range(of: "setenv(\"CODEX_HOME\", codexTestHome, 1)\n"), "the process's own environment")
    let installed = try XCTUnwrap(rest.range(of: "ChildStartCheck.install { executable, workingFolder in\n"))
    XCTAssertLessThan(set.lowerBound, installed.lowerBound)
    XCTAssertFalse(
      DebugPtyTapSourceTests.releaseCode(configuration).contains("setenv"), "the process's environment changes in Debug only")
    XCTAssertTrue(
      rest.contains(
        "if let problem = CodexTestHomeFlag.recheck(home: codexTestHome, identity: identity, realHomes: realHomes) {\n"
          + "          AppModel.stopLaunch(problem.description)"))
    XCTAssertTrue(
      rest.contains(
        "guard CodexTestHomeFlag.isCodex(executable: executable, codexExecutablePath: codexExecutablePath) else { return }\n"
          + "        if let problem = CodexTestHomeFlag.launchRefusal(\n"
          + "          folder: workingFolder, codexHome: codexTestHome, realHomes: realHomes)\n"
          + "        {\n"
          + "          throw ChildStartCheck.Refusal(problem.description)"))
    let model = try Self.code("App/Sources/AppModel.swift")
    let check = try XCTUnwrap(model.range(of: "AgentToolchainConfiguration.installCodexTestHomeCheck()\n    #endif"))
    let launch = try XCTUnwrap(model.range(of: "self.launchEnvironment =\n"))
    XCTAssertLessThan(check.lowerBound, launch.lowerBound)
    XCTAssertFalse(DebugPtyTapSourceTests.releaseCode(model).contains("installCodexTestHomeCheck"), "Debug only")
    let spawnPoints = [
      "Packages/CommandOSShell/Sources/CommandOSShell/BoundedProcess/SpawnedChild.swift":
        "#if DEBUG\n      do {\n        try ChildStartCheck.run(executable: spec.executableURL.path, workingFolder: spec.workingDirectory.path)\n      } catch {\n        NSLog(\"Corc: \\(error.localizedDescription)\")\n        return .failure(SpawnError(code: EPERM))",
      "Packages/SessionPaneCore/Sources/SessionPaneCore/SessionLauncher.swift":
        "#if DEBUG\n      try ChildStartCheck.run(\n        executable: request.configuredExecutablePath ?? request.commandName, workingFolder: request.projectDirectory)\n    #endif",
      "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexCLIProbe.swift":
        "#if DEBUG\n      do {\n        try ChildStartCheck.run(executable: executablePath, workingFolder: FileManager.default.currentDirectoryPath)\n      } catch {\n        NSLog(\"Corc: \\(error.localizedDescription)\")\n        return nil",
    ]
    for (path, text) in spawnPoints {
      XCTAssertTrue(try Self.code(path).contains(text), "\(path) starts a child unchecked")
    }
    let file = try Self.code("Packages/CommandOSShell/Sources/CommandOSShell/ChildStartCheck.swift")
    let lines = file.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(lines.first, "#if DEBUG")
    XCTAssertEqual(lines.last, "#endif")
  }

  /// ⟲ (LOW-6) Every child's environment has the test home: Claude panes, shell panes, whatever a child starts in turn
  /// — `AppModel` builds its one launch environment with the pinned variables, empty in every other run. (MED-1) The
  /// readers of `<folder>/.codex` layers get the toolchain's skip.
  func testEveryChildsEnvironmentHasTheTestHomeAndTheLayersSkipTheRealHomes() throws {
    let configuration = try Self.code(Self.configuration)
    XCTAssertTrue(configuration.contains("codexTestHome.map { [\"CODEX_HOME\": $0] } ?? [:]"))
    let model = try Self.code("App/Sources/AppModel.swift")
    XCTAssertTrue(
      model.contains(
        "?? ProcessLaunchEnvironment(\n"
          + "        resolver: LoginShellEnvironmentResolver(), pinned: AgentToolchainConfiguration.pinnedLaunchEnvironment)"))
    let app = try Self.sources(in: "App/Sources")
    XCTAssertEqual(
      app.filter { $0.code.contains("LoginShellEnvironmentResolver(") }.map(\.path), ["App/Sources/AppModel.swift"],
      "one launch environment")
    XCTAssertTrue(
      configuration.contains("codexTestHome: codexTestHome, realCodexHomes: everyRealCodexHome)"),
      "the toolchain knows the real homes to skip")
    XCTAssertTrue(try Self.code(Self.planner).contains("codexLayerSkip: toolchain.codexLayerSkip)"))
    XCTAssertTrue(
      try Self.code("App/Sources/Orchestration/Signals/AgentSignalsService.swift")
        .contains("layerSkip: AgentToolchainConfiguration.current.codexLayerSkip)"))
    XCTAssertTrue(
      try Self.code("Packages/OrchestrationCore/Sources/OrchestrationCore/AgentLaunchLookups.swift")
        .contains("hasManagedPreferences: CodexMCPServerCheck.hasManagedPreferences, layerSkip: codexLayerSkip))"))
  }

  /// ⟲ (A9) The candidate dict itself is the test home alone, not only `current`: every account check (Settings ▸
  /// Agents, its model lists, readiness) and the toolchain read it, so the owner's homes are never looked at.
  func testTheCandidateDictIsReplaced() throws {
    let configuration = try Self.code(Self.configuration)
    XCTAssertTrue(
      configuration.contains(
        "private static let codexHomes: [Workspace: String] = codexTestHome.map { [.personal: $0] } ?? realCodexHomes"))
    XCTAssertEqual(
      Self.count("realCodexHomes", in: configuration), 4, "its definition, the dict, the Debug read and the toolchain's skip")
    XCTAssertTrue(
      configuration.contains("? (claudeHomes, current.claudeConfigDirByWorkspace) : (codexHomes, current.codexHomeByWorkspace)"),
      "Settings ▸ Agents' rows read the replaced dict")
    XCTAssertTrue(
      configuration.contains(
        "codexHomeByWorkspace: AgentToolchainDiscovery.existingHomes(codexHomes, exists: isDirectory),\n"
          + "    codexTestHome: codexTestHome, realCodexHomes: everyRealCodexHome)"))
  }

  // MARK: Every Codex child

  /// Every App and package source that names a way to start a child (`processStartPatterns`, comments out): how many
  /// times, how a Codex child it starts gets `CODEX_HOME` or why it starts none, and the source text that proves that
  /// word: `(file, text)`, checked by `testTheCensusWordsAreTrue`.
  private struct ProcessSite {
    let starts: Int
    let home: String
    let proofFile: String
    let proofText: String

    init(_ starts: Int, _ home: String, in file: String, _ text: String) {
      self.starts = starts
      self.home = home
      proofFile = file
      proofText = text
    }
  }

  private static let oc = "Packages/OrchestrationCore/Sources/OrchestrationCore/"
  private static let processSites: [String: ProcessSite] = [
    "App/Sources/Snapshot/SnapshotStage.swift": ProcessSite(
      1, "no Codex: a snapshot's scripted stand-in, /bin/zsh", in: "App/Sources/Snapshot/SnapshotStage.swift",
      "configuredExecutablePath: \"/bin/zsh\""),
    "Packages/AgentBridgeCore/Sources/AgentBridgeCore/StatusLine/StatusLineRelay.swift": ProcessSite(
      1, "no Codex: Claude's status line, the user's command under /bin/sh",
      in: "Packages/AgentBridgeCore/Sources/AgentBridgeCore/StatusLine/StatusLineRelay.swift",
      "public static let shellPath = \"/bin/sh\""),
    "Packages/AgentStateCore/Sources/journal-probe/main.swift": ProcessSite(
      1, "no Codex: a test probe's /bin/sleep", in: "Packages/AgentStateCore/Sources/journal-probe/main.swift",
      "posix_spawn(&child, \"/bin/sleep\""),
    "Packages/CommandOSShell/Sources/CommandOSShell/BoundedProcess/SpawnedChild.swift": ProcessSite(
      1, "the bounded runner: runs the spec it is given, environment and all; ChildStartCheck first",
      in: "Packages/CommandOSShell/Sources/CommandOSShell/BoundedProcess/SpawnedChild.swift",
      "try ChildStartCheck.run(executable: spec.executableURL.path"),
    "Packages/CommandOSShell/Sources/CommandOSShell/LoginShellRun.swift": ProcessSite(
      1, "no Codex of Corc's: the login shell; an rc file's codex inherits the setenv'd CODEX_HOME",
      in: "Packages/CommandOSShell/Sources/CommandOSShell/ProcessLaunchEnvironment.swift",
      "environment: environment ?? ProcessInfo.processInfo.environment"),
    "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcClaudeLeg.swift": ProcessSite(
      1, "no Codex: Corc's Claude leg", in: "App/Sources/Corc/Answers/CorcAnswerInputs.swift",
      "configHome: account.configHome"),
    "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcCodexLeg.swift": ProcessSite(
      1, "codex --version and login status: AuditEnvironment.codex with the account's configHome (current.accounts)",
      in: "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcCodexLeg.swift",
      "base: places.baseEnvironment, codexHome: account.configHome"),
    "Packages/FileWorkspaceCore/Sources/FileWorkspaceCore/Tree/GitIgnoredPaths.swift": ProcessSite(
      2, "no Codex: both children run /usr/bin/git to read ignore rules",
      in: "Packages/FileWorkspaceCore/Sources/FileWorkspaceCore/Tree/GitIgnoredPaths.swift",
      "git.executableURL = URL(fileURLWithPath: \"/usr/bin/git\")"),
    "Packages/GitPanelCore/Sources/GitPanelCore/GitCommandRunner.swift": ProcessSite(
      1, "no Codex: git", in: "Packages/GitPanelCore/Sources/GitPanelCore/GitCommandRunner.swift",
      "process.arguments = [\"git\"] + GitFolderPrograms.arguments(arguments)"),
    oc + "AgentBannerEnvironment.swift": ProcessSite(
      1, "no Codex of Corc's: a shell pane runs the user's own shell; its environment has the test home",
      in: oc + "AgentBannerEnvironment.swift", "public static func shell("),
    oc + "AgentCLIChecks.swift": ProcessSite(
      1, "codex --version (the planner's versionCheckEnvironment) and the notice check (the account's home)",
      in: planner, "toolchain.versionCheckEnvironment(provider, launchEnvironment.baseEnvironment)"),
    oc + "AgentLaunchResolver.swift": ProcessSite(
      2, "a Codex pane: codexHomeByWorkspace; a Claude pane: its environment has the test home",
      in: oc + "AgentLaunchResolver.swift", "[toolchain.codexHomeEnvironmentVariable: codexHome]"),
    oc + "AgentSignInResolver.swift": ProcessSite(
      2, "the codex login pane: codexHomeByWorkspace; claude auth login: its environment has the test home",
      in: oc + "AgentSignInResolver.swift", "environmentOverrides: [toolchain.codexHomeEnvironmentVariable: codexHome]"),
    oc + "ClaudeProjectSettings.swift": ProcessSite(
      1, "no Codex: git", in: oc + "ClaudeProjectSettings.swift", "git: String = \"/usr/bin/git\""),
    oc + "CodexCLIProbe.swift": ProcessSite(
      2, "codex --help: the environment it is given (the launcher's codexCheckEnvironment); ChildStartCheck first",
      in: launcher, "CodexCLIProbe(environment: toolchain.codexCheckEnvironment(ProcessInfo.processInfo.environment))"),
    oc + "CodexProjectTrust.swift": ProcessSite(
      1, "no Codex: git", in: oc + "CodexProjectTrust.swift", "git: String = \"/usr/bin/git\""),
    oc + "Rotation/ProtectedOperationScan.swift": ProcessSite(
      1, "no Codex: git", in: oc + "Rotation/ProtectedOperationScan.swift", "git: String = \"/usr/bin/git\""),
    "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CorcCodexFence.swift": ProcessSite(
      1, "codex exec for Corc's answers: the request's codexHome (the account's)",
      in: "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CorcCodexFence.swift",
      "codexHome: request.codexHome"),
    "Packages/PlaybookCore/Sources/PlaybookRunner/Command/AuditCLIVersionReader.swift": ProcessSite(
      1, "a playbook's codex --version: the audit environment with the account's home",
      in: "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CodexAuditAdapter.swift",
      "try AuditEnvironment.codex(base: base, codexHome: account.configHome, launchDirectory: folder)"),
    "Packages/PlaybookCore/Sources/PlaybookRunner/Command/AuditCommand.swift": ProcessSite(
      1, "a playbook's codex exec: the audit environment with the account's home",
      in: "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CodexAuditCommand.swift",
      "base: request.baseEnvironment, codexHome: codexHome"),
    "Packages/PlaybookCore/Sources/PlaybookRunner/Run/RunProcessReaper.swift": ProcessSite(
      1, "no child: the word Process in a message", in: "Packages/PlaybookCore/Sources/PlaybookRunner/Run/RunProcessReaper.swift",
      "\"Process \\(recorded.pid) is now another program"),
    "Packages/ProjectMoveCore/Sources/ProjectMoveCore/RepositoryIdentity.swift": ProcessSite(
      1, "no Codex: git", in: "Packages/ProjectMoveCore/Sources/ProjectMoveCore/RepositoryIdentity.swift",
      "arguments: [\"git\", \"-C\""),
    "Packages/SnapshotCore/Sources/SnapshotCore/SnapshotFixture.swift": ProcessSite(
      1, "no Codex: git", in: "Packages/SnapshotCore/Sources/SnapshotCore/SnapshotFixture.swift",
      "process.executableURL = URL(fileURLWithPath: \"/usr/bin/git\")"),
    "Packages/TerminalCore/Sources/TerminalCore/PTYSession.swift": ProcessSite(
      5, "the PTY runner: runs the launch request it is given (panes; SessionLauncher runs ChildStartCheck first)",
      in: "Packages/SessionPaneCore/Sources/SessionPaneCore/SessionLauncher.swift",
      "try ChildStartCheck.run(\n        executable: request.configuredExecutablePath ?? request.commandName"),
    "Packages/UsageCore/Sources/UsageCore/Probe/ProcessProbeRunner.swift": ProcessSite(
      1, "the usage probe (codex app-server): the account's configHome", in: "Packages/UsageCore/Sources/UsageCore/Probe/ProbeCommand.swift",
      "accountOverrides: [\"CODEX_HOME\": codexHome]"),
    "Packages/UsageCore/Sources/UsageCore/SignIn/ProcessSignInRunner.swift": ProcessSite(
      1, "codex login status: the account's configHome", in: "Packages/UsageCore/Sources/UsageCore/SignIn/SignInCommand.swift",
      "accountOverrides: [\"CODEX_HOME\": codexHome]"),
  ]

  /// What names a way to start a child: a spec or a launch request of ours, any use of the `Process` type (word bounded:
  /// never `ProcessInfo`, `BoundedProcess`), NSTask, NSAppleScript, the posix_spawn and exec families, the forks and
  /// popen. `system(` is not one: no Swift source here calls libc's, and two unrelated names share it
  /// (`ThemeInk.system`, `ClaudeTranscriptParser.system`).
  private static let processStartPatterns = [
    #"\bBoundedProcessSpec\("#, #"\bSessionLaunchRequest\("#, #"\bProcess\b"#, #"\bNSTask\b"#, #"\bNSAppleScript\b"#,
    #"\bNSUserScriptTask\b"#, #"\bposix_spawnp?\("#, #"\bexec(l|le|lp|v|ve|vp|vP|vpe)\("#, #"\bv?fork\("#, #"\bforkpty\("#,
    #"\bpopen\("#,
  ]

  private static func starts(in code: String) throws -> Int {
    try processStartPatterns.reduce(0) { total, pattern in
      let regex = try NSRegularExpression(pattern: pattern)
      return total + regex.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
    }
  }

  /// ⟲ (d1 L5) The patterns catch each way the review planted a child past the old markers, and the others of each
  /// family; they don't catch the names that only look like one.
  func testTheCensusPatternsCatchEveryWayToStartAChild() throws {
    let caught = [
      "try Process.run(url, arguments: [])", "let a = Foundation.Process()", "return Process()",
      "let p: Process = .init()", "Process.launchedProcess(launchPath: \"/x\", arguments: [])",
      "posix_spawnp(&pid, \"x\", nil, nil, argv, envp)", "posix_spawn(&pid, \"x\", nil, nil, argv, envp)",
      "NSAppleScript(source: \"\")", "NSTask()", "NSUserScriptTask()", "vfork()", "fork()", "forkpty(&a, nil, nil, nil)",
      "execv(path, argv)", "execve(path, argv, envp)", "execvp(path, argv)", "execl(path, nil)", "popen(\"x\", \"r\")",
      "BoundedProcessSpec(executableURL: url)", "SessionLaunchRequest(commandName: \"x\")",
    ]
    for code in caught {
      XCTAssertGreaterThan(try Self.starts(in: code), 0, "missed: \(code)")
    }
    let notCaught = [
      "ProcessInfo.processInfo.environment", "BoundedProcess()", "runProcess()", "ProcessTreeController()",
      "posix_spawnattr_init(&a)", "posix_spawn_file_actions_init(&a)", "executable(path)", "theming.system(x)",
    ]
    for code in notCaught {
      XCTAssertEqual(try Self.starts(in: code), 0, "caught: \(code)")
    }
  }

  /// ⟲ The census: the files that name a way to start a child, and how many times each, are exactly the listed ones. A
  /// new file, or a new start in a listed file, fails until it is listed with how its Codex children get the test home,
  /// or why it starts none.
  func testEveryProcessStartIsListed() throws {
    let sources = try Self.allSources()
    XCTAssertGreaterThan(sources.count, 300, "the sources were not found")
    var starting: [String: Int] = [:]
    for file in sources {
      let starts = try Self.starts(in: file.code)
      if starts > 0 { starting[file.path] = starts }
    }
    let listed = Self.processSites.mapValues(\.starts)
    let unlisted = starting.filter { listed[$0.key] != $0.value }.map { "\($0.key): \($0.value)" }.sorted()
    XCTAssertEqual(unlisted, [], "starts children but not as the census says: say how its Codex children get CODEX_HOME")
    XCTAssertEqual(
      Set(listed.keys).subtracting(starting.keys).sorted(), [], "in the census but starts no child process now")
  }

  /// ⟲ (d1 L5) Each census word is true: its own proof text is in its proof file, so a child that stops getting its home
  /// that way fails here. A site that runs no Codex says so in its first words.
  func testTheCensusWordsAreTrue() throws {
    for (path, site) in Self.processSites {
      XCTAssertFalse(site.home.isEmpty, path)
      XCTAssertTrue(try Self.code(site.proofFile).contains(site.proofText), "\(path): \(site.proofFile) no longer holds its proof")
      let sayCodex = site.home.lowercased().contains("codex") || site.home.contains("runner")
      XCTAssertTrue(site.home.hasPrefix("no ") || sayCodex, "\(path) says neither that it runs no Codex nor how it does")
    }
  }

  /// ⟲ (d1 L5) What the census can't read is known and pinned. The code in App and Packages that isn't Swift is exactly
  /// this list, and none of it starts a process of Corc's: two tools a person runs and the avatar's web code. The vendored
  /// SwiftTerm has its own way to start a child (`LocalProcess`, `Pty`): nothing in App or Packages uses it.
  func testWhatTheCensusCantReadIsKnown() throws {
    let extensions: Set<String> = ["c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "sh", "py", "js", "rb", "pl"]
    var found: [String] = []
    for folder in ["App", "Packages"] {
      let base = Self.root.appendingPathComponent(folder)
      let walker = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
      for case let file as URL in walker {
        let name = file.lastPathComponent
        if name == ".build" || name == "DerivedData" || name.hasSuffix(".xcodeproj") {
          walker.skipDescendants()
          continue
        }
        if extensions.contains(file.pathExtension) { found.append(String(file.path.dropFirst(Self.root.path.count + 1))) }
      }
    }
    let avatar = "Packages/CorcAvatarCore/Sources/CorcAvatarHost/"
    XCTAssertEqual(
      found.sorted(),
      [
        avatar + "Host/corc-bridge.js", avatar + "Runtime/corc-animations.js", avatar + "Runtime/corc-arm-3d.js",
        avatar + "Runtime/corc-controller.js", avatar + "Runtime/corc-renderer.js",
        "Packages/ThemeCore/Tools/extract-syntax-tokens.py", "Packages/ThemeCore/Tools/extract-useai-palettes.py",
      ], "code the census can't read: is it a way to start Codex?")
    let vendored = try NSRegularExpression(pattern: #"\b(LocalProcess|LocalProcessDelegate|LocalProcessTerminalView|Pty|forkAndExec)\b"#)
    for file in try Self.allSources() {
      XCTAssertEqual(
        vendored.numberOfMatches(in: file.code, range: NSRange(file.code.startIndex..., in: file.code)), 0,
        "\(file.path) starts a child through the vendored SwiftTerm")
    }
  }

  /// ⟲ The App builds one toolchain, `AgentToolchainConfiguration.current`, and names the owner's Codex homes only
  /// there: every child reads the mapped one.
  func testTheAppBuildsOneToolchain() throws {
    let app = try Self.sources(in: "App/Sources")
    XCTAssertEqual(app.filter { $0.code.contains("AgentToolchain(") }.map(\.path), [Self.configuration])
    XCTAssertEqual(app.filter { $0.code.contains("/.codex") }.map(\.path), [Self.configuration])
    XCTAssertEqual(app.filter { $0.code.contains("CodexCLIProbe(") }.map(\.path), [Self.launcher])
    XCTAssertEqual(app.filter { $0.code.contains("AgentCLIChecks(") }.map(\.path), [Self.planner])
  }

  /// ⟲ (A9) Each Codex child of the App takes the test home from the one toolchain: `--version` (the planner, both
  /// reads), `--help` (the launcher's probe), the notice check (the account's home), the panes and the sign-in pane
  /// (the resolvers over `current`), usage and sign-in checks (`toolchain.accounts`), Corc's answers
  /// (`current.accounts`) and playbooks (`toolchain.accounts`).
  func testEveryCodexChildTakesItsHomeFromTheToolchain() throws {
    let planner = try Self.code(Self.planner)
    XCTAssertEqual(
      Self.count("toolchain.versionCheckEnvironment(provider, launchEnvironment.baseEnvironment)", in: planner), 2,
      "launchVersion and cachedVersion")
    XCTAssertEqual(
      Self.count("launchEnvironment.baseEnvironment", in: planner), 3,
      "the two version reads and the notice check: no Codex child gets the bare base")
    XCTAssertTrue(
      planner.contains("launchEnvironment.baseEnvironment.merging([variable: codexHome]) { _, home in home }"),
      "the notice check runs in the account's home")
    XCTAssertTrue(planner.contains("for (_, codexHome) in toolchain.codexHomeByWorkspace {"))
    XCTAssertTrue(planner.contains("toolchain.codexHomeByWorkspace[subscription.workspace].map(codexNoticesParse(codexHome:))"))

    let launcher = try Self.code(Self.launcher)
    XCTAssertTrue(launcher.contains("toolchain: AgentToolchain = AgentToolchainConfiguration.current"))
    XCTAssertTrue(
      launcher.contains(
        "self.toolchain = toolchain\n"
          + "    self.codexProbe = CodexCLIProbe(environment: toolchain.codexCheckEnvironment(ProcessInfo.processInfo.environment))\n"
          + "    self.resolver = AgentLaunchResolver(toolchain: toolchain)"))

    let usage = try Self.code("App/Sources/Usage/UsageStore.swift")
    XCTAssertTrue(usage.contains("toolchain: AgentToolchain = AgentToolchainConfiguration.current"))
    XCTAssertEqual(Self.count("configHome: account.configHome", in: usage), 2, "the usage probes and the sign-in checks")
    XCTAssertEqual(Self.count("toolchain.accounts.map { account in", in: usage), 2)
    let model = try Self.code("App/Sources/AppModel.swift")
    XCTAssertTrue(model.contains("usage = UsageStore(launchEnvironment: self.launchEnvironment)"), "the default toolchain")

    let answers = try Self.code("App/Sources/Corc/Answers/CorcAnswerInputs.swift")
    XCTAssertTrue(answers.contains("return AgentToolchainConfiguration.current.accounts.map { account in"))
    XCTAssertTrue(answers.contains("configHome: account.configHome"))

    let playbooks = try Self.code("App/Sources/Playbooks/PlaybookService.swift")
    XCTAssertTrue(playbooks.contains("let toolchain = AgentToolchainConfiguration.current\n    let accounts = toolchain.accounts"))

    let readiness = try Self.code("App/Sources/Orchestration/ProviderReadinessSource.swift")
    XCTAssertTrue(readiness.contains("let request = try AgentSignInResolver(toolchain: AgentToolchainConfiguration.current)"))
  }
}
