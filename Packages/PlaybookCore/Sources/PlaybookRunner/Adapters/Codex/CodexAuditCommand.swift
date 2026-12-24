import Foundation
import SessionAllocation

/// The pinned headless Codex command for an audit (provider parity PP8 #2, plan §4.4). The argv is
/// PB0's (`docs/evidence/playbooks-cli-probe-2026-10-01.md`) with PP0's read fence in place of
/// `--sandbox read-only` (`docs/evidence/provider-parity-probe-2026-10-01.md`, item 5 and run E2):
///
/// - Built-in `:read-only` reads any file, and 0.157.1 refuses `sandbox_mode` next to
///   `default_permissions`, so there is NO `--sandbox`. A permission profile, `audit`, makes only
///   `:minimal` and the copy readable, and denies both temp roots and `/private/var/tmp` (without
///   those denies they are readable AND writable roots — PP0 p1). It works under
///   `--ignore-user-config`.
/// - Project docs are off (`project_doc_max_bytes=0`): Codex reads `AGENTS.md` in its own process,
///   outside the sandbox, and follows a symlink out of the repo (A3, PP0).
/// - `view_image` is off: an audit needs no images (PP0's recommended keys).
/// - The skills list is off (PP9 D3): Codex's own process lists every skill under `.codex/` and
///   `.agents/` (and in HOME and CODEX_HOME) by name and description, following a linked skill
///   folder out of the copy. `skills.include_instructions=false` drops the list from the request;
///   `skills.bundled.enabled=false` drops Codex's own skills and stops it writing them into
///   CODEX_HOME. No key turns skills off: a `$name` mention in the prompt still pulls a skill in whole.
///   So the copy's skill links are checked before the command is built (`CodexSkillLinks`), and every
///   `$` in the prompt is followed by `mentionBreak`, which no mention survives.
/// - Never `-c mcp_servers`: it applies even with `--ignore-user-config` (PB0 X0).
/// - The tool list is locked (R29): `-c model_catalog_json` names the version's pinned catalog
///   (`CodexToolList`), whose models have no code mode and no collaboration tools. A version with no
///   list, or a model not in it, refuses the run.
///
/// Codex is never wrapped in an outer `sandbox-exec`: a sandbox inside one fails, so every tool
/// command would (PP0 item 6). Codex audits stay off: only `AuditCommandBuilder` builds commands for
/// a run, and it refuses Codex while `PlaybookTunables.isCodexAllowed` is false.
public enum CodexAuditCommand {
  /// The versions with a locked tool list (R29; PP10 #1, Codex allowed per exact pinned version):
  /// 0.157.1, the one PP0 proved this argv on. An exact pin (plan §4.4): any other version — a patch
  /// too — refuses until its argv is re-proved and its list pinned.
  public static var pinnedVersions: [AuditCLIVersion] { CodexToolList.pinned.map(\.version) }
  /// What `codex --version` prints before the number: `codex-cli 0.157.1`.
  public static let versionPrefix = "codex-cli"
  /// `--output-last-message`'s file in the run folder.
  public static let reportFileName = "agent-report.txt"
  /// A word joiner (U+2060), put after every `$` of the prompt: Codex then reads no `$name` as a
  /// skill mention (PP9 D3's headless check). The model still reads the `$`; the report drops it.
  public static let mentionBreak = "\u{2060}"
  /// The line put before a prompt that has a `$` (review LOW-1, D3): the joiner breaks shell text the
  /// model copies, so the model is told to type a plain `$`. It has no `$` of its own.
  public static let mentionBreakNote =
    "Every dollar sign in this prompt is followed by an invisible character (U+2060). "
    + "Leave it out of any command you type: type a plain dollar sign.\n\n"
  /// The permission profile's name (`default_permissions`).
  public static let permissionProfile = "audit"
  /// Every tool-bearing feature that is on in 0.157.1 except the shell — the only way Codex reads
  /// files — and code mode (PB0 V4 step 4), then `view_image` (PP0).
  public static let disabledFeatures = [
    "apps", "browser_use", "browser_use_external", "browser_use_full_cdp_access", "computer_use",
    "image_generation", "in_app_browser", "in_app_local_automation", "multi_agent", "plugins", "remote_plugin",
    "plugin_sharing", "skill_mcp_dependency_install", "tool_call_mcp_elicitation", "tool_suggest",
    "realtime_conversation", "goals", "memories", "hooks", "worktrees", "workspace_dependencies", "auth_elicitation",
    "guardian_approval", "daemon_auto_start", "shell_snapshot", "skill_search", "sleep_tool", "view_image",
  ]
  /// Executables an audit's tree may never run: computer use, the node REPL, a browser, ChatGPT
  /// (PB0 V4's watcher list), and code mode's host. `<CODEX_HOME>/plugins/` is added per account.
  /// The host is the backstop for the locked tool list (R29): it runs outside Seatbelt (PP9.1 gap 1),
  /// PP9's runs recorded it as `<Caskroom>/codex/0.157.1/bin/codex-code-mode-host`, and PP9.1's locked
  /// run started none. So a host means the lock did not hold, and the run is killed as a breach.
  public static let bannedExecutableParts = [
    "node_repl", "SkyComputerUseClient", "Computer Use", "cua_node", "ChatGPT.app", "Chrome", "codex-code-mode-host",
  ]
  /// The Codex binary's own servers (PB0 V4: `app-server`, `remote-control`; and its MCP server).
  public static let bannedSubcommands = ["app-server", "remote-control", "mcp-server"]

  /// `-c` keys that do not depend on the run: no notify hook, no update check, no web search, no
  /// history, no memories (PB0 V8), no skills list (PP9 D3; `docs/evidence/codex-audit-fence/d3-skills-check.json`).
  static let fixedSettings = [
    "notify=[]", "check_for_update_on_startup=false", #"web_search="disabled""#, #"history.persistence="none""#,
    "memories.generate_memories=false", "memories.use_memories=false", "skills.include_instructions=false",
    "skills.bundled.enabled=false",
  ]

  /// Characters Codex might read as a pattern in a permission-profile path. PP0 proved plain paths
  /// only, so a fence folder with one is refused (fail closed) until a probe shows how 0.157.1 reads
  /// them (PP9 C1).
  public static let patternCharacters: Set<Character> = ["[", "]", "*", "?", "{", "}"]

  /// Why `folder` cannot be the read fence's one readable folder: a control character (its TOML key
  /// would need an escape form Codex was never shown) or a pattern character. nil: it can.
  public static func fenceFolderProblem(_ folder: String) -> AuditCommandError? {
    if hasControlCharacter(folder) { return .unusablePath(folder) }
    if folder.contains(where: patternCharacters.contains) { return .patternCharacterInPath(folder) }
    return nil
  }

  /// The pinned argv after the executable, in PP0 E2's order, with the locked tool list after the
  /// fixed keys. `launchDirectory`: the copy's launch folder as `realpath` spells it — Codex's working
  /// folder and the one folder the profile lets it read — already passed by `fenceFolderProblem`.
  /// `toolList`: the version's pinned catalog file. The prompt is never here: `-` reads it from stdin.
  static func arguments(model: String, launchDirectory: String, reportFile: String, toolList: String) -> [String] {
    fencedArguments(
      model: model, launchDirectory: launchDirectory, reportFile: reportFile, toolList: toolList, addedFlags: [],
      addedSettings: [])
  }

  /// The fenced exec argv: the ONE code path an audit's argv (`arguments`, which adds nothing) and Corc's
  /// (`CorcCodexFence`, step 6 K1) are built by. `addedFlags` go right after `--ignore-rules`,
  /// `addedSettings` (each a `-c` value) right after the tool list; nothing else can be added or left out.
  static func fencedArguments(
    model: String, launchDirectory: String, reportFile: String, toolList: String, addedFlags: [String],
    addedSettings: [String]
  ) -> [String] {
    let settings = (fixedSettings + ["model_catalog_json=\(tomlString(toolList))"] + addedSettings)
      .flatMap { ["-c", $0] }
    return ["exec", "--ignore-user-config", "--ignore-rules"] + addedFlags + ["-c", #"approval_policy="never""#]
      + ["-m", model, "-C", launchDirectory, "--json", "--ephemeral", "--output-last-message", reportFile]
      + settings
      + disabledFeatures.flatMap { ["--disable", $0] }
      + [
        "-c", "permissions.\(permissionProfile).filesystem=\(fence(launchDirectory))",
        "-c", #"default_permissions="\#(permissionProfile)""#,
        "-c", "project_doc_max_bytes=0",
        "-",
      ]
  }

  /// PP0's p4 profile as a TOML inline table: `:minimal` and `readableFolder` read; `:tmpdir`,
  /// `:slash_tmp` and `/private/var/tmp` denied. nil when `fenceFolderProblem` refuses the folder,
  /// as `make` does.
  public static func filesystemPermissions(readableFolder: String) -> String? {
    fenceFolderProblem(readableFolder) == nil ? fence(readableFolder) : nil
  }

  /// The folder is a quoted TOML key.
  private static func fence(_ readableFolder: String) -> String {
    #"{":minimal"="read",\#(tomlString(readableFolder))="read",":tmpdir"="deny",":slash_tmp"="deny","/private/var/tmp"="deny"}"#
  }

  /// A path as a quoted TOML string: `\\` and `\"` are its only escapes (a path with a control
  /// character is refused before it gets here).
  private static func tomlString(_ path: String) -> String {
    let escaped = path.replacingOccurrences(of: #"\"#, with: #"\\"#).replacingOccurrences(of: #"""#, with: #"\""#)
    return #""\#(escaped)""#
  }

  /// Builds the pinned command with no gate. Only a probe (PP9's harness) and tests may call this:
  /// a run builds through `AuditCommandBuilder.make`, which refuses Codex while it is off.
  @_spi(AuditProbe)
  public static func make(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool = AuditCommandBuilder.directoryExists,
    realPath: (String) -> String? = AuditCommandBuilder.realPath
  ) throws(AuditCommandError) -> AuditCommand {
    try make(
      request, directoryExists: directoryExists, realPath: realPath,
      skillLinks: { CodexSkillLinks.problem(copy: $0) })
  }

  /// `skillLinks`: the copy's skills-link check (`CodexSkillLinks`), handed the copy's real path.
  /// `toolLists` and `toolListFolders`: the pinned lists, and where their resource bundle may be.
  static func make(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?,
    skillLinks: (String) -> AuditCommandError?, toolLists: [CodexToolList] = CodexToolList.pinned,
    toolListFolders: [URL] = CodexToolList.defaultSearchFolders
  ) throws(AuditCommandError) -> AuditCommand {
    let executable = try absoluteExecutable(request.account.executablePath)
    let catalog = try lockedToolList(
      request.reportedVersion, model: request.model, toolLists: toolLists, toolListFolders: toolListFolders)
    let fenced = try fencedLaunch(
      FenceRequest(
        launchDirectory: request.launchDirectory, copyFolder: request.copyFolder, reportFile: request.reportFile,
        timeLimit: request.timeLimit, prompt: request.prompt, codexHome: request.account.configHome,
        baseEnvironment: request.baseEnvironment, runTag: request.environmentTag),
      directoryExists: directoryExists, realPath: realPath, skillLinks: skillLinks)
    return AuditCommand(
      provider: .codex,
      executableURL: executable,
      arguments: arguments(
        model: request.model, launchDirectory: fenced.workingDirectory, reportFile: fenced.reportFile.path,
        toolList: catalog),
      environment: fenced.environment,
      workingDirectory: fenced.workingFolder,
      prompt: fenced.prompt,
      timeLimit: request.timeLimit,
      attestation: .codexEvents(CodexEventExpectation(reportFile: fenced.reportFile, processRules: fenced.processRules)))
  }

  /// The CLI path, which must be absolute.
  static func absoluteExecutable(_ path: String) throws(AuditCommandError) -> URL {
    guard path.hasPrefix("/") else { throw .executableNotAbsolute(path) }
    return URL(fileURLWithPath: path)
  }

  /// What a fenced command is checked and built from, besides its argv.
  struct FenceRequest {
    let launchDirectory: URL
    /// The folder whose skills links are checked (PP9 D3); the launch folder must be in it.
    let copyFolder: URL?
    let reportFile: URL?
    let timeLimit: TimeInterval
    let prompt: Data
    let codexHome: String
    let baseEnvironment: [String: String]
    /// nil: no run tag (Corc's command is no audit run, so the launch sweep never claims it).
    let runTag: String?
  }

  /// A fenced command's parts other than its argv, each checked.
  struct FencedLaunch: Equatable, Sendable {
    /// The launch folder as `realpath` spells it: Codex's working folder and the fence's one folder.
    let workingDirectory: String
    let reportFile: URL
    let environment: [String: String]
    /// The prompt with `mentionBreak` after every `$` (`breakingSkillMentions`).
    let prompt: Data
    let processRules: AuditProcessRules

    var workingFolder: URL { URL(fileURLWithPath: workingDirectory) }
  }

  /// The checks and parts every fenced command shares — the ONE code path an audit (`make`) and Corc's
  /// command (`CorcCodexFence`) both go through, in this order: the launch folder (absolute, real,
  /// fence-safe), the skills-link check of its copy, the report file, the time limit, the prompt, the
  /// account's home; then the stripped environment, the `$` transform and the process rules.
  static func fencedLaunch(
    _ request: FenceRequest, directoryExists: (String) -> Bool, realPath: (String) -> String?,
    skillLinks: (String) -> AuditCommandError?
  ) throws(AuditCommandError) -> FencedLaunch {
    guard request.launchDirectory.isFileURL, request.launchDirectory.path.hasPrefix("/") else {
      throw .launchDirectoryNotAbsolute(request.launchDirectory.path)
    }
    guard let workingDirectory = realPath(request.launchDirectory.path) else {
      throw .launchDirectoryMissing(request.launchDirectory.path)
    }
    if let problem = fenceFolderProblem(workingDirectory) { throw problem }
    try checkCopy(request.copyFolder, workingDirectory: workingDirectory, realPath: realPath, skillLinks: skillLinks)
    let reportFile = try usableReportFile(request.reportFile, directoryExists: directoryExists)
    guard request.timeLimit > 0, request.timeLimit.isFinite else { throw .invalidTimeLimit }
    guard !request.prompt.isEmpty else { throw .emptyPrompt }
    let codexHome = request.codexHome
    guard directoryExists(codexHome) else { throw .configHomeMissing(codexHome) }
    let environment = try AuditEnvironment.codex(
      base: request.baseEnvironment, codexHome: codexHome, launchDirectory: URL(fileURLWithPath: workingDirectory),
      runTag: request.runTag)
    return FencedLaunch(
      workingDirectory: workingDirectory, reportFile: reportFile, environment: environment,
      prompt: breakingSkillMentions(request.prompt),
      processRules: AuditProcessRules(
        workingDirectory: workingDirectory,
        bannedExecutableParts: bannedExecutableParts + [pluginsFolder(codexHome: realPath(codexHome) ?? codexHome)],
        bannedSubcommands: bannedSubcommands))
  }

  /// PP9 D3: Codex loads skills from its working folder up to the copy's root, in its own process.
  /// That folder must be in the copy, and no link in the copy's skills folders may leave it.
  private static func checkCopy(
    _ copyFolder: URL?, workingDirectory: String, realPath: (String) -> String?,
    skillLinks: (String) -> AuditCommandError?
  ) throws(AuditCommandError) {
    guard let copyFolder else { throw .copyFolderMissing }
    guard let copy = realPath(copyFolder.path) else { throw .launchDirectoryMissing(copyFolder.path) }
    guard workingDirectory == copy || workingDirectory.hasPrefix(copy + "/") else {
      throw .launchDirectoryOutsideCopy(workingDirectory)
    }
    if let problem = skillLinks(copy) { throw problem }
  }

  /// The prompt with `mentionBreak` after every `$`, after `mentionBreakNote`; a prompt with no `$`
  /// is left as it is. `$` is one byte in UTF-8 and never part of a longer character, so the rest of
  /// the text is untouched.
  static func breakingSkillMentions(_ prompt: Data) -> Data {
    let dollar = UInt8(ascii: "$")
    guard prompt.contains(dollar) else { return prompt }
    let joiner = Array(mentionBreak.utf8)
    var out = Data(mentionBreakNote.utf8)
    for byte in prompt {
      out.append(byte)
      if byte == dollar { out.append(contentsOf: joiner) }
    }
    return out
  }

  /// Where Codex keeps plugins: nothing may run from there.
  static func pluginsFolder(codexHome: String) -> String {
    URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent("plugins", isDirectory: true).path + "/"
  }

  /// The run's version check (step 3, review F3): refuses what `make` would refuse for the version
  /// and the model — a line that is not exactly `codex-cli x.y.z`, a version with no locked tool list,
  /// a model that is not a plain name or that the list does not lock, a list missing or altered — so
  /// the refusal comes before the run makes its copy.
  static func checkPinned(
    _ reported: String, model: String, toolLists: [CodexToolList] = CodexToolList.pinned,
    toolListFolders: [URL] = CodexToolList.defaultSearchFolders
  ) throws(AuditCommandError) {
    _ = try lockedToolList(reported, model: model, toolLists: toolLists, toolListFolders: toolListFolders)
  }

  /// The path of the locked tool list that covers `model` on the exact version `reported` names.
  private static func lockedToolList(
    _ reported: String, model: String, toolLists: [CodexToolList], toolListFolders: [URL]
  ) throws(AuditCommandError) -> String {
    let toolList = try pinnedToolList(reported, in: toolLists)
    if let problem = AuditModelName.problem(model) { throw problem }
    let catalog = try toolList.catalogFile(for: model, searching: toolListFolders).path
    if hasControlCharacter(catalog) { throw .unusablePath(catalog) }
    return catalog
  }

  /// The locked tool list of the exact version `reported` names.
  private static func pinnedToolList(
    _ reported: String, in toolLists: [CodexToolList]
  ) throws(AuditCommandError) -> CodexToolList {
    let version = try reportedVersion(reported)
    guard let toolList = toolLists.first(where: { $0.version == version }) else {
      throw .toolListNotLocked(version.description)
    }
    return toolList
  }

  /// The version a `codex --version` line names; it must be exactly `codex-cli x.y.z`. Shared with
  /// Corc's command (`CorcCodexFence`), whose list must be for this exact version too.
  static func reportedVersion(_ reported: String) throws(AuditCommandError) -> AuditCLIVersion {
    let words = reported.split(whereSeparator: \.isWhitespace)
    guard words.count == 2, words[0] == versionPrefix, let version = AuditCLIVersion(reported: String(words[1])) else {
      throw .unreadableVersion(reported)
    }
    return version
  }

  /// An absolute file path whose folder (the run folder) exists.
  private static func usableReportFile(
    _ file: URL?, directoryExists: (String) -> Bool
  ) throws(AuditCommandError) -> URL {
    guard let file else { throw .reportFileNotUsable("none") }
    guard file.isFileURL, file.path.hasPrefix("/"), !hasControlCharacter(file.path),
      directoryExists(file.deletingLastPathComponent().path)
    else { throw .reportFileNotUsable(file.path) }
    return file
  }

  static func hasControlCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }
}
