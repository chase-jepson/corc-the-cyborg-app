import Darwin
import Foundation

/// The MCP servers of the user's Codex plugins (review-cx L2). Codex 0.161.0 loads an enabled plugin's
/// servers from its copy under `CODEX_HOME/plugins/cache/<marketplace>/<plugin>/<version>` — a local
/// marketplace's plugin is copied there at install, and nothing outside it loads (lane probe, `codex mcp
/// list` over a scratch CODEX_HOME). In one version folder it reads the `mcpServers` of a
/// `.codex-plugin`, `.claude-plugin` or `.cursor-plugin` manifest (a path to a file of servers, or the
/// servers themselves, bare or under `mcpServers`) and the `.mcp.json` file; an Agent Plugins
/// `plugin.json` loads `mcp.json`. A server file holds the servers bare or under `mcpServers`.
///
/// Fail closed: every cached plugin and version counts, enabled or not (Codex picks the highest version
/// of an enabled one), and every one of those files is read wherever Codex might take it from. A folder
/// that can't be listed, a file that can't be read, isn't a JSON object or writes a key twice, and a
/// manifest `mcpServers` of another kind are unknown. In the probe, Codex's own `-c mcp_servers.commandos` replaced a plugin's
/// server of that name whole; whether a session's tools do the same is unproven, so a plugin's server
/// counts as defined.
extension CodexMCPServerCheck {
  /// What a folder holds.
  public enum FolderList: Sendable, Equatable {
    /// Nothing there, or a file in its place.
    case missing
    case unreadable
    /// The names of its subfolders (a link to a folder counts).
    case folders([String])
  }

  /// The plugin cache, in `CODEX_HOME`.
  static let pluginCacheFolder = "plugins/cache"
  /// The manifests a plugin version may have, each read for its `mcpServers`.
  static let pluginManifests = [
    ".codex-plugin/plugin.json", ".claude-plugin/plugin.json", ".cursor-plugin/plugin.json", "plugin.json",
  ]
  /// The server files read in every plugin version: Codex's default and the Agent Plugins one.
  static let pluginServerFiles = [".mcp.json", "mcp.json"]

  /// Lists `path`'s subfolders, following links. A child that can't be looked at, a name that isn't
  /// UTF-8, or a read that fails partway makes it unreadable (review-flagb LOW-1).
  public static func listFolders(_ path: String) -> FolderList {
    listFolders(path, next: { readdir($0) })
  }

  /// `next`: the directory reader (`readdir`; tests pass their own). nil ends the listing; nil with
  /// `errno` set is a failed read, not the end.
  static func listFolders(_ path: String, next: (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>?) -> FolderList {
    guard let folder = opendir(path) else {
      return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
    }
    defer { closedir(folder) }
    var names: [String] = []
    while true {
      errno = 0
      guard let entry = next(folder) else { break }
      guard let name = entryName(entry.pointee) else { return .unreadable }
      guard name != ".", name != ".." else { continue }
      var info = stat()
      if stat((path as NSString).appendingPathComponent(name), &info) != 0 {
        if errno == ENOENT || errno == ENOTDIR { continue }
        return .unreadable
      }
      if info.st_mode & S_IFMT == S_IFDIR { names.append(name) }
    }
    return errno == 0 ? .folders(names) : .unreadable
  }

  /// A directory entry's name, by its length; nil when it is empty or isn't valid UTF-8 (a name decoded
  /// with replacement characters would name another file).
  static func entryName(_ entry: dirent) -> String? {
    guard entry.d_namlen > 0 else { return nil }
    return withUnsafeBytes(of: entry.d_name) { String(bytes: $0.prefix(Int(entry.d_namlen)), encoding: .utf8) }
  }

  /// The first plugin file in `codexHome`'s cache that names `server`, or that can't be told.
  static func pluginFinding(
    codexHome: String, server: String, read: (String) -> FileRead, listFolders: (String) -> FolderList
  ) -> Finding? {
    let cache = (codexHome as NSString).appendingPathComponent(pluginCacheFolder)
    let (versions, unlisted) = versionFolders(in: cache, listFolders)
    if let unlisted { return .unknown(path: unlisted) }
    for version in versions {
      if let finding = versionFinding(version, server: server, read: read) { return finding }
    }
    return nil
  }

  /// The cache's `<marketplace>/<plugin>/<version>` folders, in name order, or the first folder that
  /// can't be listed.
  private static func versionFolders(
    in cache: String, _ listFolders: (String) -> FolderList
  ) -> (versions: [String], unlisted: String?) {
    var level = [cache]
    for _ in 0..<3 {
      var next: [String] = []
      for folder in level {
        switch listFolders(folder) {
        case .missing: continue
        case .unreadable: return ([], folder)
        case .folders(let names): next += names.sorted().map { (folder as NSString).appendingPathComponent($0) }
        }
      }
      level = next
    }
    return (level, nil)
  }

  /// One plugin version: each manifest's `mcpServers`, then each server file.
  private static func versionFinding(_ version: String, server: String, read: (String) -> FileRead) -> Finding? {
    for manifest in pluginManifests.map({ (version as NSString).appendingPathComponent($0) }) {
      let object: [String: Any]
      switch jsonObject(read(manifest)) {
      case .missing: continue
      case .unknown: return .unknown(path: manifest)
      case .object(let found): object = found
      }
      switch object["mcpServers"] {
      case nil, is NSNull:
        continue
      case let servers as [String: Any]:
        if names(servers, server) { return .defined(path: manifest) }
      case let path as String:
        let file = path.hasPrefix("/") ? path : (version as NSString).appendingPathComponent(trimmingDot(path))
        if let finding = serverFileFinding(file, server: server, read: read) { return finding }
      default:
        return .unknown(path: manifest)
      }
    }
    for file in pluginServerFiles.map({ (version as NSString).appendingPathComponent($0) }) {
      if let finding = serverFileFinding(file, server: server, read: read) { return finding }
    }
    return nil
  }

  private static func serverFileFinding(_ file: String, server: String, read: (String) -> FileRead) -> Finding? {
    switch jsonObject(read(file)) {
    case .missing: return nil
    case .unknown: return .unknown(path: file)
    case .object(let servers): return names(servers, server) ? .defined(path: file) : nil
    }
  }

  /// Servers bare (`{"name": {…}}`) or under `mcpServers`.
  private static func names(_ servers: [String: Any], _ server: String) -> Bool {
    servers[server] != nil || (servers["mcpServers"] as? [String: Any])?[server] != nil
  }

  private enum JSONRead {
    case missing
    case unknown
    case object([String: Any])
  }

  private static func jsonObject(_ read: FileRead) -> JSONRead {
    switch read {
    case .missing: return .missing
    case .unreadable: return .unknown
    case .contents(let data):
      // A key written twice: Foundation keeps the first value, Codex may take the last (review-flagb).
      guard JSONDuplicateKeys.hasDuplicate(data) == false,
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { return .unknown }
      return .object(object)
    }
  }

  private static func trimmingDot(_ path: String) -> String {
    path.hasPrefix("./") ? String(path.dropFirst(2)) : path
  }
}
