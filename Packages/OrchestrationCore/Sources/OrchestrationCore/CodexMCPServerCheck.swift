import CoreFoundation
import Darwin
import Foundation

/// Whether the user's own Codex config may already define an MCP server named `commandos` for one launch
/// (review-f2 B11, fail closed, as Claude's MED-4 check). Corc passes its server as
/// `-c mcp_servers.commandos.command=…` and `….args=…`, and Codex MERGES those keys into a user table of
/// that name: the user's `env`, `cwd`, tool lists and the rest would mix into Corc's server (lane
/// probe, codex-cli 0.157.1, 2026-10-08). Then that launch gets no server at all. Read-only: nothing is
/// ever written.
///
/// The layers codex-cli 0.157.1 reads `mcp_servers` from (memory codex-credential-store-facts, lane
/// probe): the system files under `/etc/codex`; the managed preferences (MDM); an enterprise account's
/// cloud config bundle, cached in its `CODEX_HOME`; the account's `config.toml` there; its plugins' MCP
/// servers, in its plugin cache (review-cx L2, `CodexPluginServers.swift`); a TRUSTED project's
/// `.codex/config.toml` — the launch folder's own, or its git root's. Trust is not checked: every folder
/// from the launch folder up counts, read at the launch folder's real path and as given. A
/// `[profiles.*]` table counts too, though `--profile` only ever names Corc's own file. A file that is missing is skipped; one that can't be read or isn't TOML,
/// and any managed preference, make the answer "unknown", and unknown counts as defined. `layerSkip`: a Debug test-home
/// run never reads a real Codex home's config on the way up (`CodexLayerSkip`).
///
/// Corc's own file in the account's folder (`CodexMessageToolsProfile`, A8) is skipped only while it reads as Corc's, by
/// `profileIsOurs`, whose stub names `commandos` on purpose. In any other state whatever is at that path counts as the
/// user's: a `commandos` table there, or a file that can't be read, keeps the launch from getting a server, and then from
/// passing `-p` (`Parts.passesCodexProfile`).
public enum CodexMCPServerCheck {
  public typealias FileRead = ClaudeMCPServerCheck.FileRead
  public typealias Finding = ClaudeMCPServerCheck.Finding

  /// The system files codex-cli 0.157.1 reads (its binary names them).
  static let systemConfigPaths = [
    "/etc/codex/config.toml", "/etc/codex/managed_config.toml", "/etc/codex/requirements.toml",
  ]
  /// Codex's managed-preferences domain (MDM) and its keys, each a whole TOML file in base64. Not
  /// decoded: either key set makes the answer unknown.
  static let managedPreferencesDomain = "com.openai.codex"
  static let managedPreferenceKeys = ["config_toml_base64", "requirements_toml_base64"]
  /// A real config is a few KB; a larger file is unknown.
  static let maximumConfigBytes = 1 << 20
  /// The cached cloud config bundle of an enterprise account (codex's EnterpriseManaged layer, from
  /// `/api/codex/config/bundle`): it holds a whole config.toml and requirements.toml. Not decoded: when it
  /// is there, the answer is unknown (review-cx L1). The binary (codex-cli 0.161.0) names the bare file,
  /// as it names `models_cache.json` and `version.json`, which it keeps in the `CODEX_HOME` folder itself.
  static let cloudConfigCacheName = "cloud-config-bundle-cache.json"

  public static func check(
    serverName: String, codexHome: String, launchDirectory: String,
    realPath: (String) -> String? = ClaudeMCPServerCheck.realPath, read: (String) -> FileRead,
    hasManagedPreferences: () -> Bool, isPresent: (String) -> Bool = isPresent,
    listFolders: (String) -> FolderList = listFolders, layerSkip: CodexLayerSkip = .none,
    profileIsOurs: (String) -> Bool = CodexMessageToolsProfileStore.isOurs(fileAt:)
  ) -> Finding {
    let account = accountCheck(
      serverName: serverName, codexHome: codexHome, read: read, hasManagedPreferences: hasManagedPreferences,
      isPresent: isPresent, listFolders: listFolders, profileIsOurs: profileIsOurs)
    if account != .none { return account }
    let launch = [realPath(launchDirectory), launchDirectory].compactMap { $0 }
    var folders: [String] = []
    for folder in launch.flatMap(ClaudeMCPServerCheck.folders(from:)) where !folders.contains(folder) {
      folders.append(folder)
    }
    for folder in folders where !layerSkip.skips(folder: folder) {
      let path = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".codex/config.toml").path
      if let finding = finding(in: read(path), path: path, server: serverName) { return finding }
    }
    return .none
  }

  /// `check`'s layers that don't depend on the launch's folder: the system's, managed preferences, the cloud cache, the
  /// account's `config.toml`, Corc's own file, the plugins. What Settings ▸ Automation's words can know of a launch.
  public static func accountCheck(
    serverName: String, codexHome: String, read: (String) -> FileRead, hasManagedPreferences: () -> Bool,
    isPresent: (String) -> Bool = isPresent, listFolders: (String) -> FolderList = listFolders,
    profileIsOurs: (String) -> Bool = CodexMessageToolsProfileStore.isOurs(fileAt:)
  ) -> Finding {
    for path in systemConfigPaths {
      if let finding = finding(in: read(path), path: path, server: serverName) { return finding }
    }
    if hasManagedPreferences() { return .unknown(path: managedPreferencesDomain) }
    let home = URL(fileURLWithPath: codexHome, isDirectory: true)
    let cloudCache = home.appendingPathComponent(cloudConfigCacheName).path
    if isPresent(cloudCache) { return .unknown(path: cloudCache) }
    let user = home.appendingPathComponent("config.toml").path
    if let finding = finding(in: read(user), path: user, server: serverName) { return finding }
    let profile = CodexMessageToolsProfile.path(codexHome: codexHome)
    if !profileIsOurs(profile), let finding = finding(in: read(profile), path: profile, server: serverName) {
      return finding
    }
    if let finding = pluginFinding(codexHome: codexHome, server: serverName, read: read, listFolders: listFolders) {
      return finding
    }
    return .none
  }

  /// Reads a config file as Codex would, through a link, a regular file only, capped.
  public static func readFile(_ path: String) -> FileRead {
    var info = stat()
    if stat(path, &info) != 0 { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
    guard let data = ClaudeStatusLineResolver.readSettingsFile(path, maximumBytes: maximumConfigBytes) else {
      return .unreadable
    }
    return .contents(data)
  }

  /// Whether anything is at `path` (a link counts, even a dangling one). A check that fails for another
  /// reason than "not there" counts as there: the safe side.
  public static func isPresent(_ path: String) -> Bool {
    var info = stat()
    if lstat(path, &info) == 0 { return true }
    return errno != ENOENT && errno != ENOTDIR
  }

  /// Whether either managed-preferences key is set for Codex's domain. Read only; nothing is decoded.
  public static func hasManagedPreferences() -> Bool {
    managedPreferenceKeys.contains { key in
      CFPreferencesCopyAppValue(key as CFString, managedPreferencesDomain as CFString) != nil
    }
  }

  /// A key path that names `mcp_servers.<server>` anywhere in it (under a profile too) defines it.
  private static func finding(in read: FileRead, path: String, server: String) -> Finding? {
    switch read {
    case .missing: return nil
    case .unreadable: return .unknown(path: path)
    case .contents(let data):
      guard let text = String(data: data, encoding: .utf8), let keys = try? TOMLKeyPaths.paths(in: text) else {
        return .unknown(path: path)
      }
      let names = keys.contains { key in
        zip(key, key.dropFirst()).contains { $0 == "mcp_servers" && $1 == server }
      }
      return names ? .defined(path: path) : nil
    }
  }
}
