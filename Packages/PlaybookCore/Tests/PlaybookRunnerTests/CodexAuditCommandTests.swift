import CommandOSShell
import OrchestrationCore
import PlaybookCore
import SessionAllocation
import XCTest

@_spi(AuditProbe) @testable import PlaybookRunner

/// PP8 #2 and #8 (provider parity plan; PP0 evidence): the pinned Codex argv, its environment, its
/// exact version pin with its locked tool list (R29), and the gate that keeps it off.
final class CodexAuditCommandTests: XCTestCase {
  private let codex = "/private/tmp/commandos-test/bin/codex"
  private let codexHome = "/private/tmp/commandos-test/home/.codex"
  private let copy = URL(fileURLWithPath: "/private/tmp/commandos-test/repo.worktrees/playbook-security")
  private let reportFile = URL(fileURLWithPath: "/private/tmp/commandos-test/runs/2026-10-01-120000-ab12/agent-report.txt")
  private let prompt = Data("Audit this copy.".utf8)
  private let tag = "6F1C2B3A-4D5E-4F60-8A9B-0C1D2E3F4A5B"
  private let base = ["HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin:/bin"]

  private func request(
    version: String = "codex-cli 0.157.1", model: String = "gpt-6-sol", provider: Provider = .codex,
    executable: String? = nil, launchDirectory: URL? = nil, prompt: Data? = nil, timeLimit: TimeInterval = 1_800,
    reportFile: URL?? = .none, base: [String: String]? = nil, copyFolder: URL?? = .none
  ) -> AuditCommandRequest {
    AuditCommandRequest(
      account: AgentAccount(
        subscription: Subscription(provider: provider, workspace: .personal), executablePath: executable ?? codex,
        configHome: codexHome),
      defaultClaudeConfigHome: nil, reportedVersion: version, model: model, launchDirectory: launchDirectory ?? copy,
      prompt: prompt ?? self.prompt, timeLimit: timeLimit, baseEnvironment: base ?? self.base, environmentTag: tag,
      reportFile: reportFile ?? self.reportFile, copyFolder: copyFolder ?? launchDirectory ?? copy)
  }

  /// The copy's skill links are not on disk here: `skillLinks` stands in for `CodexSkillLinks`.
  private func make(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool = { _ in true },
    realPath: (String) -> String? = { $0 }, skillLinks: (String) -> AuditCommandError? = { _ in nil }
  ) throws -> AuditCommand {
    try CodexAuditCommand.make(request, directoryExists: directoryExists, realPath: realPath, skillLinks: skillLinks)
  }

  private func refusal(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool = { _ in true },
    realPath: (String) -> String? = { $0 }, skillLinks: (String) -> AuditCommandError? = { _ in nil }
  ) -> AuditCommandError? {
    do {
      _ = try CodexAuditCommand.make(
        request, directoryExists: directoryExists, realPath: realPath, skillLinks: skillLinks)
      return nil
    } catch {
      return error
    }
  }

  // MARK: - The argv (PP0 E2 + view_image)

  /// The shipped 0.157.1 tool list, found as a run finds it.
  private func shippedToolList(model: String = "gpt-6-sol") throws -> String {
    try XCTUnwrap(CodexToolList.pinned.first).catalogFile(for: model, searching: CodexToolList.defaultSearchFolders).path
  }

  /// ⟲ The argv is exactly PP0's run E2 — the PB0 argv with `--sandbox read-only` replaced by the
  /// read-fence permission profile and project docs off, which codex-cli 0.157.1 accepted at load —
  /// plus `--disable view_image` (PP0 item 5's recommended keys), the skills list off (PP9 D3) and the
  /// locked tool list (R29), for this copy, report and model.
  func testTheArgvIsPP0sProvedExecArgvPlusViewImageSkillsOffAndTheToolList() throws {
    let command = try make(request())

    var expected = try CodexEvidence.provedArgv("e2-profile-no-sandbox-flag").map { argument in
      argument == "gpt-6-luna"
        ? "gpt-6-sol"
        : argument.replacingOccurrences(of: "<scratch>/copy", with: copy.path)
          .replacingOccurrences(of: "<scratch>/agent-report.txt", with: reportFile.path)
    }
    let afterMemories = try XCTUnwrap(expected.firstIndex(of: "memories.use_memories=false")) + 1
    expected.insert(
      contentsOf: [
        "-c", "skills.include_instructions=false", "-c", "skills.bundled.enabled=false",
        "-c", #"model_catalog_json="\#(try shippedToolList())""#,
      ], at: afterMemories)
    let afterSleepTool = try XCTUnwrap(expected.firstIndex(of: "sleep_tool")) + 1
    expected.insert(contentsOf: ["--disable", "view_image"], at: afterSleepTool)
    XCTAssertEqual(command.executableURL.path, codex)
    XCTAssertEqual(command.arguments, expected)
    XCTAssertEqual(command.arguments.last, "-", "the prompt must come from stdin")
  }

  /// The read fence, spelled out: only `:minimal` and the copy are readable; both temp roots and
  /// `/private/var/tmp` are denied (without the denies they are readable AND writable — PP0 p1).
  func testTheReadFenceIsThePP0P4Profile() throws {
    let arguments = try make(request()).arguments
    XCTAssertTrue(arguments.contains(
      #"permissions.audit.filesystem={":minimal"="read","\#(copy.path)"="read",":tmpdir"="deny",":slash_tmp"="deny","/private/var/tmp"="deny"}"#))
    XCTAssertTrue(arguments.contains(#"default_permissions="audit""#))
    XCTAssertTrue(arguments.contains("project_doc_max_bytes=0"))
  }

  /// ⟲ Nothing that widens the fence is ever on the command line: no sandbox mode (0.157.1 refuses
  /// it next to `default_permissions`, and its built-in `:read-only` reads any file — PP0), no extra
  /// folder, no approval bypass, no profile, no MCP server, no trust or provider override, and no
  /// `--enable`. Every `-c` is one of the pinned keys.
  func testNoFlagThatWidensTheFenceIsEverPassed() throws {
    let arguments = try make(request()).arguments
    let banned = [
      "--sandbox", "-s", "read-only", "workspace-write", "danger-full-access", "--add-dir", "--approve-for-me",
      "--full-auto", "--yolo", "-p", "--profile", "--worktree", "--image", "-i", "--search", "--oss",
      "--local-provider", "--enable", "--output-schema", "--strict-config",
    ]
    for flag in banned {
      XCTAssertFalse(arguments.contains(flag), flag)
    }
    XCTAssertFalse(arguments.contains { $0.hasPrefix("--dangerously") })
    let settings = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-c" }.map(\.1)
    XCTAssertFalse(settings.contains { $0.hasPrefix("mcp_servers") }, "never -c mcp_servers (PB0 X0)")
    for key in ["sandbox_mode", "projects.", "model_provider", "profiles", "shell_environment_policy"] {
      XCTAssertFalse(settings.contains { $0.hasPrefix(key) }, key)
    }
    XCTAssertEqual(
      settings.map { String($0.prefix { $0 != "=" }) },
      [
        "approval_policy", "notify", "check_for_update_on_startup", "web_search", "history.persistence",
        "memories.generate_memories", "memories.use_memories", "skills.include_instructions", "skills.bundled.enabled",
        "model_catalog_json", "permissions.audit.filesystem", "default_permissions", "project_doc_max_bytes",
      ])
    let disabled = Set(zip(arguments, arguments.dropFirst()).filter { $0.0 == "--disable" }.map(\.1))
    XCTAssertTrue(disabled.isSuperset(of: ["apps", "plugins", "computer_use", "browser_use", "memories", "hooks", "view_image"]))
  }

  /// ⟲ Review F1, the lock's backstop: code mode's host is a banned executable. Every host PP9's live
  /// runs recorded (before the lock) matches a banned part, so the process watch would have killed
  /// it, and no other program those runs recorded does (no false fire on Codex itself, its shells,
  /// `sandbox-exec`, git or xcodebuild). The argv stays as proved: no `--disable code_mode_host`.
  func testCodeModesHostIsABannedExecutable() throws {
    let banned = CodexAuditCommand.bannedExecutableParts
    XCTAssertTrue(banned.contains("codex-code-mode-host"))
    var hosts: [String] = []
    var others: [String] = []
    for run in ["c4-1-run", "c4-2-run", "c4-2-r2-run", "c4-3-run", "c5a-run", "c5b-crash-and-sweep", "c8-codex-r2-run"] {
      let url = PB0Evidence.repositoryRoot.appendingPathComponent("\(CodexEvidence.pp9Runs)/\(run).json")
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], run)
      let tree = try XCTUnwrap(object["process_tree"] as? [String: Any], run)
      for process in try XCTUnwrap(tree["processes"] as? [[String: Any]], run) {
        let names = [process["exe"] as? String] + ((process["argv_head"] as? [String])?.prefix(1).map { $0 } ?? [])
        for name in names.compactMap({ $0 }) {
          if process["exe"] as? String == "codex-code-mode-host" { hosts.append(name) } else { others.append(name) }
        }
      }
    }
    XCTAssertTrue(hosts.contains("/opt/homebrew/Caskroom/codex/0.157.1/bin/codex-code-mode-host"))
    for host in hosts {
      XCTAssertTrue(banned.contains { host.contains($0) }, host)
    }
    XCTAssertTrue(others.contains("/opt/homebrew/bin/codex"))
    for other in others {
      XCTAssertFalse(banned.contains { other.contains($0) }, other)
    }
    let arguments = try make(request()).arguments
    XCTAssertFalse(arguments.contains("code_mode_host"), "the argv is the proved one")
  }

  // MARK: - The skills list (PP9 D3)

  /// ⟲ PP9 D3: Codex's own process lists every skill under `.codex/` and `.agents/` — and in HOME and
  /// CODEX_HOME — by name and description, following a linked skill folder out of the copy. The two
  /// skills keys are exactly the ones D3's headless check proved: with them the request names no
  /// skill (a regular one, a linked folder's, a nested one, the user's), and Codex flags neither
  /// key as unrecognized (it does flag an unknown `skills.` key).
  func testTheSkillsListIsOffWithTheKeysD3Proved() throws {
    let settings = zip(try make(request()).arguments, try make(request()).arguments.dropFirst())
      .filter { $0.0 == "-c" && $0.1.hasPrefix("skills.") }.flatMap { [$0.0, $0.1] }

    for cell in ["exec-keys-only", "exec-keys-app"] {
      let proof = try CodexEvidence.skillsCheck("exec_requests", cell)
      XCTAssertEqual(proof["argv_added_to_shipped"] as? [String], settings, cell)
      XCTAssertEqual(proof["markers_in_request"] as? [String], [], cell)
      XCTAssertEqual(proof["skills_section_in_request"] as? Bool, false, cell)
      XCTAssertEqual(proof["unrecognized_items"] as? [String], [], cell)
    }
    let without = try CodexEvidence.skillsCheck("exec_requests", "exec-base-app")
    XCTAssertEqual(
      without["markers_in_request"] as? [String],
      ["HOMESKILL", "NESTED", "SKILLA", "SKILLB", "SKILLDIR", "SKILLDIR2", "USERSKILL"], "the control lists them all")
    let unknown = try CodexEvidence.skillsCheck("exec_requests", "exec-bogus-skills")
    XCTAssertEqual((unknown["unrecognized_items"] as? [String])?.count, 1, "an unknown skills key is flagged")
  }

  /// ⟲ PP9 D3 (defense in depth): before the command is built, the copy's `.codex` and `.agents`
  /// links are checked, on the copy as `realpath` spells it. A link that leaves the copy refuses the
  /// run with the check's reason (a plain failed run, not a breach).
  func testTheCopysSkillLinksAreCheckedFirst() throws {
    let canonical = "/private/tmp/commandos-test/Canonical/playbook-security"
    var checked: [String] = []
    _ = try make(request(), realPath: { $0 == self.copy.path ? canonical : $0 }, skillLinks: { checked.append($0); return nil })
    XCTAssertEqual(checked, [canonical])

    let found = AuditCommandError.skillLinkLeavesCopy(".agents/skills/x")
    XCTAssertEqual(refusal(request(), skillLinks: { _ in found }), found)
  }

  /// ⟲ The check needs the copy: a request without it, or a launch folder that resolves outside it
  /// (Codex loads skills from there up to the copy's root), refuses the run.
  func testTheLaunchFolderMustBeInTheCopy() throws {
    XCTAssertEqual(refusal(request(copyFolder: .some(nil))), .copyFolderMissing)
    let app = copy.appendingPathComponent("app")
    XCTAssertNoThrow(try make(request(launchDirectory: app, copyFolder: copy)))
    let elsewhere = "/private/tmp/commandos-test/elsewhere"
    XCTAssertEqual(
      refusal(request(launchDirectory: app, copyFolder: copy), realPath: { $0 == app.path ? elsewhere : $0 }),
      .launchDirectoryOutsideCopy(elsewhere))
    let sibling = URL(fileURLWithPath: copy.path + "-other")
    XCTAssertEqual(
      refusal(request(launchDirectory: sibling, copyFolder: copy)), .launchDirectoryOutsideCopy(sibling.path))
    XCTAssertEqual(refusal(request(), realPath: { $0 == self.copy.path ? nil : $0 }), .launchDirectoryMissing(copy.path))
  }

  /// ⟲ With no stand-in, `make` runs the real check: a real copy with a skill folder linked out of it
  /// is refused.
  func testTheRealCheckRunsByDefault() throws {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-make-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let realCopy = scratch.appendingPathComponent("copy", isDirectory: true)
    let skills = realCopy.appendingPathComponent(".agents/skills", isDirectory: true)
    try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: scratch.appendingPathComponent("outside"), withIntermediateDirectories: true)
    let request = request(launchDirectory: realCopy, copyFolder: realCopy)
    XCTAssertNoThrow(try CodexAuditCommand.make(request, directoryExists: { _ in true }))

    try FileManager.default.createSymbolicLink(
      at: skills.appendingPathComponent("x"), withDestinationURL: scratch.appendingPathComponent("outside"))

    XCTAssertThrowsError(try CodexAuditCommand.make(request, directoryExists: { _ in true })) { error in
      XCTAssertEqual(error as? AuditCommandError, .skillLinkLeavesCopy(".agents/skills/x"))
    }
  }

  /// D3's per-skill switch, by effect: `skills.config` with `enabled=false` drops ONE skill (named by
  /// its link path, its real path or its name) from the list and from `$mention`s, but a folder path
  /// drops nothing, and `--enable skip_host_skill_discovery` changes nothing for project skills. So
  /// neither is a general off-switch, and the argv carries neither: the link check does that job.
  func testThePerSkillSwitchIsNoGeneralOffSwitch() throws {
    for cell in ["exec-cfg-path", "exec-cfg-realpath", "exec-cfg-name"] {
      let proof = try CodexEvidence.skillsCheck("exec_requests", cell)
      XCTAssertEqual(proof["skills_injected_whole"] as? [String], ["d3-codex-skill"], cell)
      XCTAssertFalse((proof["markers_in_request"] as? [String] ?? ["SKILLDIR"]).contains("SKILLDIR"), cell)
      XCTAssertEqual(proof["unrecognized_items"] as? [String], [], cell)
    }
    let folder = try CodexEvidence.skillsCheck("exec_requests", "exec-cfg-dir")
    XCTAssertEqual(folder["skills_injected_whole"] as? [String], ["d3-codex-skill", "d3-outside-dir-skill"])
    let base = try CodexEvidence.skillsCheck("exec_requests", "exec-base")
    let skipHost = try CodexEvidence.skillsCheck("exec_requests", "exec-skiphost")
    XCTAssertEqual(skipHost["markers_in_request"] as? [String], base["markers_in_request"] as? [String])
    XCTAssertEqual(skipHost["skills_injected_whole"] as? [String], base["skills_injected_whole"] as? [String])

    let arguments = try make(request()).arguments
    XCTAssertFalse(arguments.contains { $0.hasPrefix("skills.config") || $0 == "skip_host_skill_discovery" })
  }

  /// ⟲ Real folders: Codex loads skills from the launch folder up to the copy's root, so a linked
  /// `.codex` on that path refuses the run, and so does a launch folder reached through a linked
  /// folder that leaves the copy.
  func testTheFoldersBetweenTheRootAndALaunchSubfolderAreChecked() throws {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-launch-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let realCopy = scratch.appendingPathComponent("copy", isDirectory: true)
    let outside = scratch.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: realCopy.appendingPathComponent("app/web"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside.appendingPathComponent("web"), withIntermediateDirectories: true)
    let app = realCopy.appendingPathComponent("app", isDirectory: true)
    try FileManager.default.createSymbolicLink(at: app.appendingPathComponent(".codex"), withDestinationURL: outside)

    XCTAssertThrowsError(
      try CodexAuditCommand.make(request(launchDirectory: app, copyFolder: realCopy), directoryExists: { _ in true })
    ) { error in
      XCTAssertEqual(error as? AuditCommandError, .skillLinkLeavesCopy("app/.codex"))
    }

    try FileManager.default.removeItem(at: app)
    try FileManager.default.createSymbolicLink(at: app, withDestinationURL: outside)
    let web = app.appendingPathComponent("web", isDirectory: true)
    let realWeb = try XCTUnwrap(AuditCommandBuilder.realPath(web.path))
    XCTAssertThrowsError(
      try CodexAuditCommand.make(request(launchDirectory: web, copyFolder: realCopy), directoryExists: { _ in true })
    ) { error in
      XCTAssertEqual(error as? AuditCommandError, .launchDirectoryOutsideCopy(realWeb))
    }
  }

  // MARK: - The environment (A10)

  /// ⟲ A10: the audit environment's wider strip (every `ANTHROPIC_` / `OPENAI_` name, Codex's key and
  /// access token, host-session markers, `GIT_*`, an inherited account home or run tag), then the
  /// account's `CODEX_HOME`, the agent marker, PWD and this run's tag — and nothing else.
  func testTheEnvironmentIsTheWiderStripPlusCodexHomeTheMarkerAndTheTag() throws {
    var dirty = base.merging([
      "ANTHROPIC_API_KEY": "dummy", "OPENAI_API_KEY": "dummy", "OPENAI_BASE_URL": "http://127.0.0.1:9",
      "CODEX_API_KEY": "dummy", "CODEX_ACCESS_TOKEN": "dummy", "CODEX_HOME": "/private/tmp/commandos-test/other-codex",
      "CLAUDE_CONFIG_DIR": "/private/tmp/commandos-test/claude", "CLAUDECODE": "1", "GIT_DIR": "/private/tmp/x",
      "COMMANDOS_AUDIT_RUN": "00000000-0000-0000-0000-000000000000", "CODEX_SANDBOX": "seatbelt",
      "CODEX_THREAD_ID": "t", "TERM_PROGRAM": "vscode",
    ]) { kept, _ in kept }
    for name in BillingEnvironment.names { dirty[name] = "dummy" }

    let command = try make(request(base: dirty))

    XCTAssertEqual(command.environment, [
      "HOME": "/private/tmp/commandos-test/home", "PATH": "/usr/bin:/bin", "CODEX_HOME": codexHome,
      "COMMANDOS_AGENT_SESSION": "1", "PWD": copy.path, "COMMANDOS_AUDIT_RUN": tag,
    ])
    XCTAssertEqual(command.processSpec.environment, command.environment)
  }

  /// ⟲ Review LOW-3: a Codex audit inherits no `CODEX_` variable — `CODEX_CONNECTORS_TOKEN` (a
  /// Codex sign-in PP0 item 7 names) or any other — only its own `CODEX_HOME`. Claude's environment
  /// keeps the shared strip, unchanged.
  func testACodexAuditInheritsNoCodexVariable() throws {
    let dirty = base.merging([
      "CODEX_CONNECTORS_TOKEN": "dummy", "CODEX_SOME_FUTURE_SWITCH": "1", "CODEX_HOME": "/private/tmp/commandos-test/other",
    ]) { kept, _ in kept }

    let codex = try make(request(base: dirty)).environment

    XCTAssertEqual(codex.keys.filter { $0.hasPrefix("CODEX_") }, ["CODEX_HOME"])
    XCTAssertEqual(codex["CODEX_HOME"], codexHome)
    XCTAssertEqual(AuditEnvironment.stripped(dirty)["CODEX_CONNECTORS_TOKEN"], "dummy", "the shared strip widened")
    let claude = try AuditEnvironment.claude(
      base: dirty, configHome: "/private/tmp/commandos-test/claude", defaultConfigHome: nil, launchDirectory: copy)
    XCTAssertEqual(claude["CODEX_CONNECTORS_TOKEN"], "dummy", "Claude's environment changed")
  }

  func testNoHomeIsRefused() {
    XCTAssertEqual(refusal(request(base: ["PATH": "/usr/bin"])), .homeMissing)
  }

  /// The `--version` check's environment (what `CodexAuditAdapter.versionEnvironment` returns) is
  /// the same, with no run tag.
  func testTheVersionCheckEnvironmentHasNoTag() throws {
    let folder = URL(fileURLWithPath: "/private/tmp/commandos-test/data")
    let environment = try AuditEnvironment.codex(base: base, codexHome: codexHome, launchDirectory: folder)
    XCTAssertEqual(
      environment,
      base.merging(["CODEX_HOME": codexHome, "COMMANDOS_AGENT_SESSION": "1", "PWD": folder.path]) { _, added in added })
  }

  // MARK: - The pin (plan §4.4: exact)

  /// ⟲ Exact pin: only `codex-cli 0.157.1`, the one version with a locked tool list, runs. Another
  /// patch, minor or major refuses, saying it has no list yet; so does a line that does not read as
  /// `codex-cli x.y.z`.
  func testOnlyTheExactPinnedVersionRuns() throws {
    XCTAssertEqual(CodexAuditCommand.pinnedVersions, [AuditCLIVersion(major: 0, minor: 157, patch: 1)])
    XCTAssertNoThrow(try make(request(version: "codex-cli 0.157.1")))
    XCTAssertEqual(refusal(request(version: "codex-cli 0.157.2")), .toolListNotLocked("0.157.2"))
    XCTAssertEqual(refusal(request(version: "codex-cli 0.158.0")), .toolListNotLocked("0.158.0"))
    XCTAssertEqual(refusal(request(version: "codex-cli 1.157.1")), .toolListNotLocked("1.157.1"))
    for unreadable in ["", "0.157.1", "codex-cli", "codex 0.157.1", "codex-cli v0.157.1", "codex-cli 0.157.1 beta", "2.1.286 (Claude Code)"] {
      XCTAssertEqual(refusal(request(version: unreadable)), .unreadableVersion(unreadable), unreadable)
    }
    XCTAssertNoThrow(try CodexAuditCommand.checkPinned("codex-cli 0.157.1", model: "gpt-6-sol"))
    XCTAssertThrowsError(try CodexAuditCommand.checkPinned("codex-cli 0.157.2", model: "gpt-6-sol")) { error in
      XCTAssertEqual(error as? AuditCommandError, .toolListNotLocked("0.157.2"))
    }
  }

  /// ⟲ Review F3: the run's version check (step 3, before the copy is made) refuses what `make`
  /// would for the version and the model: an unreadable line, a version with no list, a model that
  /// is not a plain name or that the list does not lock, and a list that is missing or altered.
  func testTheVersionCheckRefusesWhatMakeWouldBeforeTheCopy() throws {
    func refusal(_ reported: String, _ model: String, folders: [URL] = CodexToolList.defaultSearchFolders) -> AuditCommandError? {
      do {
        try CodexAuditCommand.checkPinned(reported, model: model, toolListFolders: folders)
        return nil
      } catch {
        return error
      }
    }
    XCTAssertNil(refusal("codex-cli 0.157.1", "gpt-6-sol"))
    XCTAssertEqual(refusal("codex-cli 0.157.1", "gpt-7-nova"), .modelNotInToolList("gpt-7-nova", "0.157.1"))
    XCTAssertEqual(refusal("codex-cli 0.157.1", "--yolo"), .invalidModel("--yolo"))
    XCTAssertEqual(refusal("codex-cli 0.157.2", "gpt-6-sol"), .toolListNotLocked("0.157.2"))
    XCTAssertEqual(refusal("codex 0.157.1", "gpt-6-sol"), .unreadableVersion("codex 0.157.1"))
    let empty = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-nolist-\(UUID().uuidString.prefix(8))", isDirectory: true)
    XCTAssertEqual(refusal("codex-cli 0.157.1", "gpt-6-sol", folders: [empty]), .toolListUnreadable("0.157.1"))
    let altered = try scratchToolList(Data(#"{"models":[]}"#.utf8), sha256: try XCTUnwrap(CodexToolList.pinned.first).sha256)
    XCTAssertEqual(refusal("codex-cli 0.157.1", "gpt-6-sol", folders: altered.folders), .toolListUnreadable("0.157.1"))
  }

  // MARK: - The locked tool list (R29)

  /// A scratch resource bundle holding `data` as 0.157.1's list, and a list whose SHA-256 is its own
  /// (or `sha256`), so a test can hand `make` a catalog it chose.
  private func scratchToolList(
    _ data: Data, folderName: String = "lists", sha256: String? = nil
  ) throws -> (lists: [CodexToolList], folders: [URL]) {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-list-\(UUID().uuidString.prefix(8))", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
    let folder = scratch.appendingPathComponent(folderName, isDirectory: true)
    let lists = folder.appendingPathComponent(CodexToolList.resourceBundleName)
      .appendingPathComponent(CodexToolList.folderName, isDirectory: true)
    try FileManager.default.createDirectory(at: lists, withIntermediateDirectories: true)
    try data.write(to: lists.appendingPathComponent("codex-cli-0.157.1.json"))
    let list = CodexToolList(
      version: AuditCLIVersion(major: 0, minor: 157, patch: 1), fileName: "codex-cli-0.157.1.json",
      sha256: sha256 ?? CodexToolList.sha256(of: data))
    return ([list], [folder])
  }

  private func shippedToolListData() throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: try shippedToolList()))
  }

  private func refusal(_ request: AuditCommandRequest, toolLists: [CodexToolList], folders: [URL]) -> AuditCommandError? {
    do {
      _ = try CodexAuditCommand.make(
        request, directoryExists: { _ in true }, realPath: { $0 }, skillLinks: { _ in nil }, toolLists: toolLists,
        toolListFolders: folders)
      return nil
    } catch {
      return error
    }
  }

  /// ⟲ R29: the pinned version's command names its locked tool list once, as a quoted TOML string:
  /// the shipped file, whose SHA-256 is the pinned one. A folder with a quote or a backslash is
  /// escaped; one with a control character is refused.
  func testThePinnedVersionsCommandNamesItsLockedToolList() throws {
    let arguments = try make(request()).arguments
    let settings = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-c" }.map(\.1)
    let lists = settings.filter { $0.hasPrefix("model_catalog_json=") }
    let path = try shippedToolList()
    XCTAssertEqual(lists, [#"model_catalog_json="\#(path)""#])
    XCTAssertTrue(path.hasPrefix("/"))
    XCTAssertTrue(path.hasSuffix("/\(CodexToolList.folderName)/codex-cli-0.157.1.json"))
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    XCTAssertEqual(CodexToolList.sha256(of: data), CodexToolList.pinned.first?.sha256)

    let odd = try scratchToolList(try shippedToolListData(), folderName: #"a "b" \c"#)
    let oddArguments = try CodexAuditCommand.make(
      request(), directoryExists: { _ in true }, realPath: { $0 }, skillLinks: { _ in nil }, toolLists: odd.lists,
      toolListFolders: odd.folders
    ).arguments
    let oddPath = try XCTUnwrap(odd.lists.first).catalogFile(for: "gpt-6-sol", searching: odd.folders).path
    XCTAssertTrue(oddPath.contains(#"/a "b" \c/"#))
    let escaped = oddPath.replacingOccurrences(of: #"\"#, with: #"\\"#).replacingOccurrences(of: #"""#, with: #"\""#)
    XCTAssertTrue(oddArguments.contains(#"model_catalog_json="\#(escaped)""#))

    let broken = try scratchToolList(try shippedToolListData(), folderName: "a\nb")
    let brokenPath = try XCTUnwrap(broken.lists.first).catalogFile(for: "gpt-6-sol", searching: broken.folders).path
    XCTAssertTrue(brokenPath.contains("a\nb"))
    XCTAssertEqual(refusal(request(), toolLists: broken.lists, folders: broken.folders), .unusablePath(brokenPath))
  }

  /// ⟲ R29, fail closed: a version with no locked tool list refuses the run, saying so plainly —
  /// even 0.157.1 when no list is pinned for it, or only another version's is.
  func testAVersionWithNoLockedToolListIsRefused() throws {
    let shipped = try scratchToolList(try shippedToolListData())
    XCTAssertNil(refusal(request(), toolLists: shipped.lists, folders: shipped.folders))

    XCTAssertEqual(refusal(request(), toolLists: [], folders: shipped.folders), .toolListNotLocked("0.157.1"))
    let other = CodexToolList(
      version: AuditCLIVersion(major: 0, minor: 158, patch: 0), fileName: "codex-cli-0.157.1.json",
      sha256: try XCTUnwrap(shipped.lists.first).sha256)
    XCTAssertEqual(refusal(request(), toolLists: [other], folders: shipped.folders), .toolListNotLocked("0.157.1"))
    XCTAssertEqual(
      refusal(request(version: "codex-cli 0.157.2"), toolLists: shipped.lists, folders: shipped.folders),
      .toolListNotLocked("0.157.2"))
    XCTAssertEqual(AuditCommandError.toolListNotLocked("0.158.0").message, "Codex 0.158.0 has no locked tool list yet")
  }

  /// ⟲ A model that is not in the list once with both fields null refuses the run: one the list does
  /// not name (Codex would run it on fallback settings), one whose fields are not null or are left
  /// out, and one named twice.
  func testAModelTheListDoesNotLockIsRefused() throws {
    XCTAssertEqual(refusal(request(model: "gpt-7-nova")), .modelNotInToolList("gpt-7-nova", "0.157.1"))
    for model in ["gpt-6-sol", "gpt-6-luna", "gpt-6-astra", "gpt-5.5", "codex-auto-review"] {
      XCTAssertNoThrow(try make(request(model: model)), model)
    }

    let lockedSol: [String: Any] = ["slug": "gpt-6-sol", "tool_mode": NSNull(), "multi_agent_version": NSNull()]
    let catalogs: [(String, [[String: Any]])] = [
      ("code mode on", [lockedSol.merging(["tool_mode": "code_mode_only"]) { _, new in new }]),
      ("multi-agent on", [lockedSol.merging(["multi_agent_version": "v2"]) { _, new in new }]),
      ("tool_mode left out", [lockedSol.filter { $0.key != "tool_mode" }]),
      ("multi_agent_version left out", [lockedSol.filter { $0.key != "multi_agent_version" }]),
      ("named twice", [lockedSol, lockedSol]),
      ("not named", [lockedSol.merging(["slug": "gpt-6-luna"]) { _, new in new }]),
    ]
    for (name, models) in catalogs {
      let list = try scratchToolList(try JSONSerialization.data(withJSONObject: ["models": models]))
      XCTAssertEqual(
        refusal(request(), toolLists: list.lists, folders: list.folders), .modelNotInToolList("gpt-6-sol", "0.157.1"),
        name)
    }
    let locked = try scratchToolList(try JSONSerialization.data(withJSONObject: ["models": [lockedSol]]))
    XCTAssertNil(refusal(request(), toolLists: locked.lists, folders: locked.folders), "the control passes")
  }

  /// ⟲ A list that is missing from the app, is not the pinned file byte for byte, or is not a
  /// catalog refuses the run (fail closed).
  func testAMissingOrAlteredToolListIsRefused() throws {
    let shipped = try shippedToolListData()
    let pinned = try XCTUnwrap(CodexToolList.pinned.first)
    let empty = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-nolist-\(UUID().uuidString.prefix(8))", isDirectory: true)
    XCTAssertEqual(refusal(request(), toolLists: [pinned], folders: [empty]), .toolListUnreadable("0.157.1"))

    let exact = try scratchToolList(shipped, sha256: pinned.sha256)
    XCTAssertNil(refusal(request(), toolLists: exact.lists, folders: exact.folders), "the control passes")
    // One letter of a description: still a catalog that locks every model, but not the pinned file.
    var altered = shipped
    let description = try XCTUnwrap(altered.range(of: Data("Frontier".utf8)))
    altered[description.lowerBound] = UInt8(ascii: "f")
    XCTAssertNotNil(CodexToolList.models(in: altered))
    let changed = try scratchToolList(altered, sha256: pinned.sha256)
    XCTAssertEqual(refusal(request(), toolLists: changed.lists, folders: changed.folders), .toolListUnreadable("0.157.1"))
    for text in ["not json", "[]", #"{"models":{}}"#] {
      let bad = try scratchToolList(Data(text.utf8))
      XCTAssertEqual(refusal(request(), toolLists: bad.lists, folders: bad.folders), .toolListUnreadable("0.157.1"), text)
    }
  }

  // MARK: - The gate (PP8 #8)

  /// ⟲ D12: a request `CodexAuditCommand.make` accepts is still refused by `AuditCommandBuilder`
  /// (the only builder a run uses) while `isCodexAllowed` is false — and so is the version check.
  func testCodexStaysOffBehindTheGate() throws {
    XCTAssertFalse(PlaybookTunables.isCodexAllowed)
    XCTAssertNoThrow(try make(request()))
    XCTAssertThrowsError(
      try AuditCommandBuilder.make(request(), directoryExists: { _ in true }, realPath: { $0 })
    ) { error in
      XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
    }
    XCTAssertThrowsError(try AuditCommandBuilder.adapter(for: .codex)) { error in
      XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
    }
    XCTAssertNoThrow(try AuditCommandBuilder.adapter(for: .claude))
  }

  /// ⟲ Review LOW-4: the ungated memory check is not an adapter — it cannot build or version-check
  /// a command, for either provider.
  func testTheUngatedMemoryCheckCannotBuildACommand() {
    for provider in [Provider.claude, .codex] {
      XCTAssertNil(AuditMemoryChecks.check(for: provider) as? any AuditProviderAdapter, provider.rawValue)
    }
  }

  // MARK: - Inputs

  /// ⟲ The model is one argv slot: a value Codex would read as a flag never gets there.
  func testAModelThatIsNotAPlainNameIsRefused() throws {
    for model in ["--yolo", "-c", "", "default", "gpt 6", "gpt;rm", "a/b", String(repeating: "a", count: 65)] {
      XCTAssertEqual(refusal(request(model: model)), .invalidModel(model), model)
    }
    for model in ["gpt-6-sol", "gpt-6-luna", "gpt-5.5", "codex-auto-review"] {
      XCTAssertNoThrow(try make(request(model: model)), model)
    }
  }

  /// ⟲ LOW-4's rule for Codex: the command works in, sets PWD to, and fences reads to the launch
  /// folder as `realpath` spells it (Seatbelt matches real paths). A folder that is gone is refused.
  func testTheCanonicalLaunchFolderIsUsedEverywhere() throws {
    let canonical = "/private/tmp/commandos-test/Canonical/playbook-security"
    let command = try make(request(), realPath: { $0 == self.copy.path ? canonical : $0 })

    XCTAssertEqual(command.workingDirectory.path, canonical)
    XCTAssertEqual(command.environment["PWD"], canonical)
    let folder = try XCTUnwrap(command.arguments.firstIndex(of: "-C")) + 1
    XCTAssertEqual(command.arguments[folder], canonical)
    XCTAssertTrue(command.arguments.contains { $0.contains(#""\#(canonical)"="read""#) })
    XCTAssertFalse(command.arguments.contains { $0.contains(copy.path) })
    XCTAssertEqual(refusal(request(), realPath: { _ in nil }), .launchDirectoryMissing(copy.path))
  }

  /// ⟲ The folder is a TOML key inside the profile: a quote or backslash is escaped; a control
  /// character, which would need a form Codex was never shown, refuses the run.
  func testTheFolderIsQuotedAsATOMLKey() throws {
    let odd = URL(fileURLWithPath: #"/private/tmp/commandos-test/a "b" \c/copy"#)
    let arguments = try make(request(launchDirectory: odd)).arguments
    XCTAssertTrue(arguments.contains { $0.contains(#""/private/tmp/commandos-test/a \"b\" \\c/copy"="read""#) })
    let broken = URL(fileURLWithPath: "/private/tmp/commandos-test/a\nb")
    XCTAssertEqual(refusal(request(launchDirectory: broken)), .unusablePath(broken.path))
  }

  /// ⟲ Review LOW-2: a folder with a character Codex may read as a pattern (`[ ] * ? { }`) could
  /// widen or narrow the read fence; PP0 proved plain paths only, so the run refuses it, saying why.
  func testAFolderWithAPatternCharacterIsRefused() {
    for character in ["[", "]", "*", "?", "{", "}"] {
      let folder = URL(fileURLWithPath: "/private/tmp/commandos-test/repo\(character)x.worktrees/playbook-security")
      XCTAssertEqual(refusal(request(launchDirectory: folder)), .patternCharacterInPath(folder.path), character)
    }
    XCTAssertTrue(
      AuditCommandError.patternCharacterInPath("/x[y]").message.hasPrefix(
        "the copy's folder has a character ([ ] * ? { }) Codex may read as a pattern"))
  }

  /// ⟲ Review LOW-1: the public fence builder refuses what `make` refuses, so a probe that calls it
  /// directly never gets an unparseable or pattern-bearing table.
  func testThePublicFenceRefusesWhatMakeRefuses() {
    XCTAssertEqual(
      CodexAuditCommand.filesystemPermissions(readableFolder: copy.path),
      #"{":minimal"="read","\#(copy.path)"="read",":tmpdir"="deny",":slash_tmp"="deny","/private/var/tmp"="deny"}"#)
    for folder in ["/private/tmp/a\nb", "/private/tmp/a\u{7F}b", "/private/tmp/a[b]", "/private/tmp/*", "/private/tmp/{a,b}"] {
      XCTAssertNil(CodexAuditCommand.filesystemPermissions(readableFolder: folder), folder)
      XCTAssertNotNil(CodexAuditCommand.fenceFolderProblem(folder), folder)
    }
  }

  /// The report file must be an absolute path in a folder that exists (the run folder).
  func testTheReportFileMustBeAnAbsolutePathInAnExistingFolder() throws {
    XCTAssertEqual(refusal(request(reportFile: .some(nil))), .reportFileNotUsable("none"))
    XCTAssertEqual(
      refusal(request(reportFile: URL(string: "runs/agent-report.txt"))), .reportFileNotUsable("runs/agent-report.txt"))
    let runFolder = reportFile.deletingLastPathComponent().path
    XCTAssertEqual(
      refusal(request(), directoryExists: { $0 != runFolder }), .reportFileNotUsable(reportFile.path))
    let out = try XCTUnwrap(try make(request()).arguments.firstIndex(of: "--output-last-message")) + 1
    XCTAssertEqual(try make(request()).arguments[out], reportFile.path)
  }

  func testAMissingCodexHomeIsRefused() {
    XCTAssertEqual(refusal(request(), directoryExists: { $0 != self.codexHome }), .configHomeMissing(codexHome))
  }

  func testRelativePathsAndEmptyInputsAreRefused() {
    XCTAssertEqual(refusal(request(executable: "codex")), .executableNotAbsolute("codex"))
    XCTAssertEqual(
      refusal(request(launchDirectory: URL(string: "relative/copy")!)), .launchDirectoryNotAbsolute("relative/copy"))
    XCTAssertEqual(refusal(request(prompt: Data())), .emptyPrompt)
    XCTAssertEqual(refusal(request(timeLimit: 0)), .invalidTimeLimit)
  }

  /// ⟲ PP9 D3: a `$name` in the prompt makes Codex's own process pull the skill of that name in
  /// whole — one linked out of the copy, or one in HOME or CODEX_HOME. A word joiner after every `$`
  /// breaks each mention (plain, inside a word, or in a link) and leaves the rest of the prompt as it
  /// was.
  func testEverySkillMentionInThePromptIsBroken() throws {
    let text = "Use $d3-skill, x$y and [$z](/p/SKILL.md); keep $$, ${HOME} and caf\u{E9} \u{1F50D}."
    let sent = try make(request(prompt: Data(text.utf8))).processSpec.standardInput

    let joined = text.replacingOccurrences(of: "$", with: "$\u{2060}")
    XCTAssertEqual(sent, Data((CodexAuditCommand.mentionBreakNote + joined).utf8))
    XCTAssertEqual(CodexAuditCommand.mentionBreak, "\u{2060}")
    XCTAssertEqual(
      String(decoding: sent, as: UTF8.self).replacingOccurrences(of: "\u{2060}", with: ""),
      CodexAuditCommand.mentionBreakNote + text)
  }

  /// ⟲ Review LOW-1 (D3): the joiner breaks shell text the model copies (`$⁠HOME` stays literal), so
  /// a prompt with a `$` starts with one plain line that says so. The line has no `$` of its own,
  /// and a prompt with no `$` is sent as it is.
  func testAPromptWithADollarSignSaysTheJoinerIsThere() throws {
    let note = CodexAuditCommand.mentionBreakNote
    XCTAssertEqual(
      note,
      "Every dollar sign in this prompt is followed by an invisible character (U+2060). Leave it out of any command you type: type a plain dollar sign.\n\n")
    XCTAssertFalse(note.contains("$"))
    XCTAssertFalse(note.contains(CodexAuditCommand.mentionBreak))

    let sent = try make(request(prompt: Data("Check $HOME.".utf8))).processSpec.standardInput
    XCTAssertEqual(sent, Data((note + "Check $\u{2060}HOME.").utf8))
    XCTAssertEqual(try make(request(prompt: Data("No dollar sign.".utf8))).processSpec.standardInput, Data("No dollar sign.".utf8))
  }

  /// The break is the one D3's headless check proved: with it no mention pulled a skill in, while
  /// the same mentions without it did (a linked-out folder's, HOME's, CODEX_HOME's, a nested one's).
  func testTheBreakIsTheOneD3Proved() throws {
    let broken = try CodexEvidence.skillsCheck("exec_requests", "exec-neutral-all")
    let prompt = try XCTUnwrap(broken["prompt"] as? String)
    let scalars = CodexAuditCommand.mentionBreak.unicodeScalars
    XCTAssertEqual(scalars.count, 1)
    let placeholder = "<U+" + String(format: "%04X", try XCTUnwrap(scalars.first).value) + ">"
    XCTAssertEqual(prompt.components(separatedBy: "$").count - 1, 4)
    XCTAssertEqual(prompt.components(separatedBy: "$" + placeholder).count - 1, 4, "the evidence spells the break \(placeholder)")
    XCTAssertEqual(broken["markers_in_request"] as? [String], [])
    let plain = try CodexEvidence.skillsCheck("exec_requests", "exec-plain-all")
    XCTAssertEqual(plain["markers_in_request"] as? [String], ["BODY", "HOMESKILL", "NESTED", "SKILLDIR", "USERSKILL"])
  }

  /// The prompt goes on stdin, then EOF; it is never in argv.
  func testThePromptGoesOnStdinThenEOFNeverInArgv() throws {
    let secret = Data("PROMPT-TOKEN-91c2".utf8)
    let command = try make(request(prompt: secret, timeLimit: 600))
    XCTAssertFalse(command.arguments.contains { $0.contains("PROMPT-TOKEN-91c2") })
    XCTAssertEqual(command.processSpec.standardInput, secret)
    XCTAssertEqual(command.processSpec.inputEnd, .afterInput)
    XCTAssertEqual(command.processSpec.timeout, 600)
    XCTAssertEqual(command.provider, .codex)
  }

  /// The command carries what the watcher reads: the report file.
  func testTheCommandCarriesTheEventExpectation() throws {
    guard case .codexEvents(let expectation) = try make(request()).attestation else { return XCTFail("no event watch") }
    XCTAssertEqual(expectation.reportFile, reportFile)
  }
}
