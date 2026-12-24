import Darwin
import Foundation

/// Whether the user's own Claude setup may already define an MCP server named `commandos` for one launch
/// (corc4's MED-4 ruling, fail closed). Corc pre-approves its five tools by exact name
/// (`mcp__commandos__<tool>`); a server of the user's with that name would get the same names, so the
/// pre-approval would approve that server's tools too. Then the launch passes no `permissions.allow` entries, and
/// the Agents sheet says so. Read-only: nothing is ever written.
///
/// The places Claude reads MCP servers from: the managed `managed-mcp.json`; the account's `.claude.json`
/// (`~/.claude.json` for the default account, `<CLAUDE_CONFIG_DIR>/.claude.json` for another) — its
/// user-scope `mcpServers` and the local-scope `projects[<folder>].mcpServers` — and the project's
/// `.mcp.json`. Claude keys a local-scope server by the physical path it was added in (`getcwd`), which
/// need not be the spelling Corc launches with (`/tmp` and `/private/tmp`, a case-insensitive
/// `~/projects`): so a `commandos` server under ANY project counts (review-f2 MF2, corc4's ruling; a
/// false positive only makes Claude ask before each tool). Every `.mcp.json` from the launch folder up
/// counts, read at the launch folder's real path and as given. A file that is missing is skipped; one
/// that can't be read or isn't JSON makes the answer "unknown", and unknown counts as defined.
public enum ClaudeMCPServerCheck {
  public static let managedPath = "/Library/Application Support/ClaudeCode/managed-mcp.json"
  /// `.claude.json` holds the user's project history as well, so it may be large.
  static let maximumConfigBytes = 64 * 1024 * 1024

  public enum Finding: Sendable, Equatable {
    case none
    /// `path` defines a server named `name`.
    case defined(path: String)
    /// `path` couldn't be read or parsed, or the check ran out of time: counted as defined.
    case unknown(path: String)

    /// Whether the launch must pass no allow entries.
    public var mayDefineServer: Bool { self != .none }
  }

  /// What a read found.
  public enum FileRead: Sendable, Equatable {
    case missing
    case unreadable
    case contents(Data)
  }

  /// The account's `.claude.json` files: `<account>/.claude.json`, and `~/.claude.json` beside the
  /// default account's `~/.claude` folder.
  public static func userConfigFiles(accountConfigDirectory: String, isDefaultAccount: Bool) -> [String] {
    let account = URL(fileURLWithPath: accountConfigDirectory, isDirectory: true)
    var files = [account.appendingPathComponent(".claude.json").path]
    if isDefaultAccount { files.append(account.deletingLastPathComponent().appendingPathComponent(".claude.json").path) }
    return files
  }

  /// The launch folder and every folder above it, nearest first.
  public static func folders(from launchDirectory: String) -> [String] {
    var folders: [String] = []
    // Not `standardizedFileURL`: it rewrites `/private/tmp` to `/tmp`, another spelling than realpath's.
    var path = launchDirectory.count > 1 && launchDirectory.hasSuffix("/") ? String(launchDirectory.dropLast()) : launchDirectory
    while folders.count < 256 {
      folders.append(path)
      let parent = (path as NSString).deletingLastPathComponent
      if parent == path || parent.isEmpty { break }
      path = parent
    }
    return folders
  }

  public static func check(
    serverName: String, launchDirectory: String, accountConfigDirectory: String, isDefaultAccount: Bool,
    realPath: (String) -> String? = realPath, read: (String) -> FileRead
  ) -> Finding {
    let launch = [realPath(launchDirectory), launchDirectory].compactMap { $0 }
    var folders: [String] = []
    for folder in launch.flatMap(Self.folders(from:)) where !folders.contains(folder) { folders.append(folder) }
    let mcpFiles = [managedPath] + folders.map { URL(fileURLWithPath: $0).appendingPathComponent(".mcp.json").path }
    for path in mcpFiles {
      if let finding = finding(in: read(path), path: path, server: serverName, inProjects: false) { return finding }
    }
    for path in userConfigFiles(accountConfigDirectory: accountConfigDirectory, isDefaultAccount: isDefaultAccount) {
      if let finding = finding(in: read(path), path: path, server: serverName, inProjects: true) { return finding }
    }
    return .none
  }

  /// `check` on a thread of its own, waited for at most `timeout`: a file on a stale network mount never
  /// holds the launch. Out of time → unknown (no pre-approval).
  public static func lookUp(
    serverName: String, launchDirectory: String, accountConfigDirectory: String, isDefaultAccount: Bool,
    timeout: TimeInterval = ClaudeStatusLineResolver.lookupTimeout,
    read: @escaping @Sendable (String) -> FileRead = readFile
  ) -> Finding {
    BoundedWork.run(timeout: timeout) {
      check(
        serverName: serverName, launchDirectory: launchDirectory, accountConfigDirectory: accountConfigDirectory,
        isDefaultAccount: isDefaultAccount, read: read)
    } ?? .unknown(path: launchDirectory)
  }

  /// Reads a config file as Claude would, through a link, a regular file only, capped.
  public static func readFile(_ path: String) -> FileRead {
    var info = stat()
    if stat(path, &info) != 0 { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
    guard let data = ClaudeStatusLineResolver.readSettingsFile(path, maximumBytes: maximumConfigBytes) else {
      return .unreadable
    }
    return .contents(data)
  }

  /// The folder's physical path (`realpath`), or nil when it can't be resolved.
  public static func realPath(_ path: String) -> String? {
    guard let resolved = Darwin.realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  /// `mcpServers` in the file's top level, or (`inProjects`) in any `projects[*]` entry.
  private static func finding(in read: FileRead, path: String, server: String, inProjects: Bool) -> Finding? {
    switch read {
    case .missing: return nil
    case .unreadable: return .unknown(path: path)
    case .contents(let data):
      guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unknown(path: path) }
      if names(object["mcpServers"], server) { return .defined(path: path) }
      guard inProjects, let projects = object["projects"] as? [String: Any] else { return nil }
      let local = projects.values.contains { names(($0 as? [String: Any])?["mcpServers"], server) }
      return local ? .defined(path: path) : nil
    }
  }

  private static func names(_ servers: Any?, _ server: String) -> Bool {
    (servers as? [String: Any])?[server] != nil
  }
}
